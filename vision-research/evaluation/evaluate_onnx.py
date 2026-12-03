"""Exact-board evaluation of an ONNX ChessQ-style model (logits [1,64,13])
on a manifest, independent of the Swift pipeline — useful to cross-check
the app's preprocessing and to evaluate the ONNX/INT8 releases.

    python evaluation/evaluate_onnx.py ../models/cq-nano-384-v6-onnx-int8-r1.onnx \
        datasets/chessred/manifest-chessred2k-test.json --crop gt
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common import labels_to_placement, load_manifest, placement_to_labels  # noqa: E402

MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)


def piece_inclusive_crop(img: Image.Image, corners: np.ndarray, side=0.03, top=0.12) -> Image.Image:
    x0, y0 = corners.min(axis=0)
    x1, y1 = corners.max(axis=0)
    w, h = x1 - x0, y1 - y0
    box = (max(0, x0 - w * side), max(0, y0 - h * top), min(img.width, x1 + w * side), min(img.height, y1 + w * side))
    return img.crop(tuple(int(round(v)) for v in box))


def main() -> None:
    import onnxruntime as ort

    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("manifest", type=Path)
    ap.add_argument("--crop", choices=["none", "gt"], default="none")
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()
    sess = ort.InferenceSession(args.model, providers=["CPUExecutionProvider"])
    inp = sess.get_inputs()[0]
    size = inp.shape[-1]
    recs = load_manifest(args.manifest)
    if args.limit:
        recs = recs[: args.limit]
    exact = squares = 0
    times = []
    for r in recs:
        img = Image.open(r.image).convert("RGB")
        if args.crop == "gt" and r.corners is not None:
            img = piece_inclusive_crop(img, r.corners)
        x = np.asarray(img.resize((size, size), Image.BILINEAR, reducing_gap=None), dtype=np.float32) / 255.0
        x = ((x - MEAN) / STD).transpose(2, 0, 1)[None]
        t0 = time.perf_counter()
        logits = sess.run(None, {inp.name: x})[0]
        times.append((time.perf_counter() - t0) * 1000)
        pred = logits[0].argmax(-1)
        truth = np.array(placement_to_labels(r.placement))
        squares += int((pred == truth).sum())
        exact += int((pred == truth).all())
    n = len(recs)
    print(json.dumps({"model": args.model, "images": n, "exact_board_accuracy": exact / max(n, 1),
                      "square_accuracy": squares / max(64 * n, 1), "median_ms": float(np.median(times)),
                      "note": "PIL antialiased bilinear resize; matches the reference preprocessing"}, indent=2))
    _ = labels_to_placement  # exported helper used by other scripts


if __name__ == "__main__":
    main()
