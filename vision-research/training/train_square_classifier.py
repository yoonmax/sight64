"""Train sight64's own per-square piece classifier.

Why: ChessQ weights are PolyForm Noncommercial. This model is trained only on
CC BY 4.0 ChessReD and the user's own opt-in images, so it can ship in a
commercial build. It classifies each square from a rectified board crop that
includes the square above (where a piece's body projects in perspective).

Splits are by game/session group so near-duplicate frames of one game never
appear in both training and evaluation.

    python training/train_square_classifier.py --config configs/square_classifier.yaml
"""

from __future__ import annotations

import argparse
import json
import random
import sys
import time
from pathlib import Path

import cv2
import numpy as np
import torch
import torch.nn as nn
import yaml
from torch.utils.data import DataLoader, Dataset

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common import labels_to_placement, load_manifest, placement_to_labels, rectify, square_crops  # noqa: E402

MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)


def augment(img: np.ndarray, corners: np.ndarray, rng: random.Random) -> tuple[np.ndarray, np.ndarray]:
    """Photometric + small geometric jitter of the corner annotation (simulates detector error)."""
    jitter = np.array([[rng.gauss(0, 6), rng.gauss(0, 6)] for _ in range(4)], dtype=np.float32)
    corners = corners + jitter
    img = img.astype(np.float32)
    img = img * rng.uniform(0.7, 1.3) + rng.uniform(-25, 25)
    if rng.random() < 0.3:
        k = rng.choice([3, 5])
        img = cv2.GaussianBlur(img, (k, k), 0)
    return np.clip(img, 0, 255).astype(np.uint8), corners


class BoardSquares(Dataset):
    """Each item is one board: 64 crops + 64 labels (canonical order)."""

    def __init__(self, records, crop: int, board_px: int, train: bool, seed: int = 0):
        self.records = [r for r in records if r.corners is not None]
        self.crop, self.board_px, self.train = crop, board_px, train
        self.rng = random.Random(seed)

    def __len__(self):
        return len(self.records)

    def __getitem__(self, i):
        r = self.records[i]
        img = cv2.imread(str(r.image))[:, :, ::-1]
        scale = 1600 / max(img.shape[:2])
        img = cv2.resize(img, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        corners = r.corners * scale
        if self.train:
            img, corners = augment(img, corners, self.rng)
        top = rectify(img, corners, size=self.board_px)
        crops = square_crops(top, out=self.crop).astype(np.float32) / 255.0
        crops = (crops - MEAN) / STD
        x = torch.from_numpy(crops).permute(0, 3, 1, 2).contiguous()
        y = torch.tensor(placement_to_labels(r.placement), dtype=torch.long)
        return x, y


def build_model(arch: str) -> nn.Module:
    import torchvision

    if arch == "mobilenet_v3_small":
        m = torchvision.models.mobilenet_v3_small(weights="DEFAULT")
        m.classifier[-1] = nn.Linear(m.classifier[-1].in_features, 13)
    elif arch == "resnet18":
        m = torchvision.models.resnet18(weights="DEFAULT")
        m.fc = nn.Linear(m.fc.in_features, 13)
    else:
        raise ValueError(arch)
    return m


def evaluate(model, loader, device) -> dict:
    model.eval()
    boards = exact = squares = correct = 0
    with torch.no_grad():
        for x, y in loader:
            b = x.shape[0]
            logits = model(x.view(-1, *x.shape[2:]).to(device)).view(b, 64, 13)
            pred = logits.argmax(-1).cpu()
            correct += (pred == y).sum().item()
            squares += y.numel()
            exact += (pred == y).all(dim=1).sum().item()
            boards += b
    return {"boards": boards, "exact_board_accuracy": exact / max(boards, 1), "square_accuracy": correct / max(squares, 1)}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", type=Path, required=True)
    ap.add_argument("--limit", type=int, default=0, help="limit training boards (smoke tests)")
    args = ap.parse_args()
    cfg = yaml.safe_load(args.config.read_text())
    torch.manual_seed(cfg["seed"])
    random.seed(cfg["seed"])
    base = args.config.parent.parent

    train = load_manifest(base / cfg["train_manifest"])
    val = load_manifest(base / cfg["val_manifest"])
    overlap = {r.group for r in train} & {r.group for r in val}
    assert not overlap, f"game groups leak across splits: {overlap}"
    if args.limit:
        train = train[: args.limit]
        val = val[: max(8, args.limit // 4)]

    device = "mps" if torch.backends.mps.is_available() else ("cuda" if torch.cuda.is_available() else "cpu")
    model = build_model(cfg["arch"]).to(device)
    tl = DataLoader(BoardSquares(train, cfg["crop"], cfg["board_px"], True, cfg["seed"]), batch_size=cfg["boards_per_batch"],
                    shuffle=True, num_workers=cfg["workers"])
    vl = DataLoader(BoardSquares(val, cfg["crop"], cfg["board_px"], False), batch_size=cfg["boards_per_batch"],
                    num_workers=cfg["workers"])
    # Empty squares dominate; weight piece classes up.
    weights = torch.tensor([cfg["empty_weight"]] + [1.0] * 12, device=device)
    loss_fn = nn.CrossEntropyLoss(weight=weights, label_smoothing=0.05)
    opt = torch.optim.AdamW(model.parameters(), lr=cfg["lr"], weight_decay=cfg["weight_decay"])
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=cfg["epochs"] * max(1, len(tl)))

    out_dir = base / cfg["output_dir"] / time.strftime("%Y%m%d-%H%M%S")
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "config.yaml").write_text(yaml.safe_dump(cfg))
    best = -1.0
    for epoch in range(cfg["epochs"]):
        model.train()
        t0, total = time.time(), 0.0
        for x, y in tl:
            b = x.shape[0]
            logits = model(x.view(-1, *x.shape[2:]).to(device))
            loss = loss_fn(logits, y.view(-1).to(device))
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
            total += loss.item() * b
        metrics = evaluate(model, vl, device)
        metrics.update(epoch=epoch, train_loss=total / max(1, len(tl.dataset)), seconds=round(time.time() - t0, 1))
        print(json.dumps(metrics))
        with (out_dir / "metrics.jsonl").open("a") as f:
            f.write(json.dumps(metrics) + "\n")
        if metrics["exact_board_accuracy"] > best:
            best = metrics["exact_board_accuracy"]
            torch.save({"arch": cfg["arch"], "state_dict": model.state_dict(), "crop": cfg["crop"],
                        "board_px": cfg["board_px"]}, out_dir / "best.pt")
    print(f"best exact-board accuracy {best:.4f} -> {out_dir}")


if __name__ == "__main__":
    main()
