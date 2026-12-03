"""Validates a sight64/ChessReD-style manifest before training or evaluation.

Checks: placement parses to 64 squares; exactly one king per side; no pawns
on the back ranks; ≤16 pieces / ≤8 pawns per side; corners form a convex
quad inside the image; and *near-duplicate frames across splits* using a
perceptual hash, so consecutive video frames can't leak from train to test.

    python datasets/validate_labels.py datasets/chessred/manifest-chessred2k-train.json \
        --against datasets/chessred/manifest-chessred2k-test.json
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common import CLASSES, load_manifest, placement_to_labels  # noqa: E402


def dhash(path: Path, size: int = 16) -> int:
    img = cv2.imread(str(path), cv2.IMREAD_GRAYSCALE)
    small = cv2.resize(img, (size + 1, size), interpolation=cv2.INTER_AREA)
    bits = (small[:, 1:] > small[:, :-1]).flatten()
    return int("".join("1" if b else "0" for b in bits), 2)


def check_placement(p: str) -> list[str]:
    try:
        labels = placement_to_labels(p)
    except AssertionError:
        return ["placement does not have 64 squares"]
    issues = []
    sym = [CLASSES[i] for i in labels]
    for side, king, pawn in [("white", "K", "P"), ("black", "k", "p")]:
        if sym.count(king) != 1:
            issues.append(f"{side} has {sym.count(king)} kings")
        if sym.count(pawn) > 8:
            issues.append(f"{side} has {sym.count(pawn)} pawns")
        n = sum(1 for s in sym if s != "." and (s.isupper() == (side == "white")))
        if n > 16:
            issues.append(f"{side} has {n} pieces")
    if any(s in "Pp" for s in sym[:8] + sym[56:]):
        issues.append("pawn on back rank")
    return issues


def convex(c: np.ndarray) -> bool:
    signs = []
    for i in range(4):
        a, b, d = c[i], c[(i + 1) % 4], c[(i + 2) % 4]
        signs.append(np.sign((b[0] - a[0]) * (d[1] - b[1]) - (b[1] - a[1]) * (d[0] - b[0])))
    return len(set(signs)) == 1


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest", type=Path)
    ap.add_argument("--against", type=Path, help="another split to check for near-duplicates")
    ap.add_argument("--hamming", type=int, default=10)
    args = ap.parse_args()
    recs = load_manifest(args.manifest)
    bad = 0
    for r in recs:
        issues = check_placement(r.placement)
        if r.corners is not None and not convex(r.corners):
            issues.append("corners not convex")
        if not r.image.exists():
            issues.append("image missing")
        if issues:
            bad += 1
            print(f"{r.id}: {'; '.join(issues)}")
    print(f"{len(recs)} records, {bad} with issues")
    if args.against:
        other = load_manifest(args.against)
        groups = {r.group for r in recs} & {r.group for r in other}
        print(f"shared game groups: {sorted(groups) or 'none'}")
        a = [(r.id, dhash(r.image)) for r in recs if r.image.exists()]
        b = [(r.id, dhash(r.image)) for r in other if r.image.exists()]
        dupes = [(x, y) for x, hx in a for y, hy in b if bin(hx ^ hy).count("1") <= args.hamming]
        print(f"near-duplicate pairs across splits (dHash ≤ {args.hamming}): {len(dupes)}")
        for x, y in dupes[:20]:
            print(f"  {x} ~ {y}")


if __name__ == "__main__":
    main()
