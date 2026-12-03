"""Converts images collected in the app (Settings ▸ Privacy ▸ Allow saving
example images, then "Save example") into a manifest for evaluation or
fine-tuning. Each session becomes its own group so frames from one session
never straddle train and test.

Copy the app's Documents/sight64-dataset folder to your Mac (Finder file
sharing), then:

    python datasets/import_sight64.py ~/Downloads/sight64-dataset --out datasets/own/manifest.json --split-ratio 0.8
"""

from __future__ import annotations

import argparse
import json
import random
from datetime import datetime
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", type=Path)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--split-ratio", type=float, default=0.8)
    ap.add_argument("--session-gap-minutes", type=float, default=20)
    ap.add_argument("--seed", type=int, default=64)
    args = ap.parse_args()

    examples = []
    for meta in sorted(args.folder.glob("*.json")):
        d = json.loads(meta.read_text())
        img = meta.with_suffix(".jpg")
        if not img.exists():
            continue
        d["_time"] = datetime.fromisoformat(d["createdAt"].replace("Z", "+00:00"))
        d["_path"] = img
        examples.append(d)
    examples.sort(key=lambda d: d["_time"])

    # Group into sessions by time gaps (consecutive frames are near-duplicates).
    group, last = 0, None
    for d in examples:
        if last and (d["_time"] - last).total_seconds() > args.session_gap_minutes * 60:
            group += 1
        d["_group"] = group
        last = d["_time"]

    groups = sorted({d["_group"] for d in examples})
    random.Random(args.seed).shuffle(groups)
    cut = int(len(groups) * args.split_ratio)
    split_of = {g: ("train" if i < cut else "test") for i, g in enumerate(groups)}

    out = {"train": [], "test": []}
    for d in examples:
        out[split_of[d["_group"]]].append({
            "id": d["id"], "path": str(d["_path"].resolve()), "placement": d["placement"],
            "corners": d.get("corners"), "game_id": d["_group"], "width": d["imageWidth"], "height": d["imageHeight"],
            "source": d.get("source"), "corrections": d.get("corrections", []),
        })
    args.out.parent.mkdir(parents=True, exist_ok=True)
    for split, recs in out.items():
        path = args.out.with_name(args.out.stem + f"-{split}.json")
        path.write_text(json.dumps({"split": split, "count": len(recs), "images": recs}, indent=1))
        print(f"{split}: {len(recs)} images in {len({r['game_id'] for r in recs})} sessions -> {path}")
    print("Note: corners saved by the app are in the processed frame's pixel space "
          "(top-left origin, clockwise from top-left), not board order.")


if __name__ == "__main__":
    main()
