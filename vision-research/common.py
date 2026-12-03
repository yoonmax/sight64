"""Shared helpers for sight64 vision research: manifests, geometry, FEN."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

import cv2
import numpy as np

# ChessQueries class order (also sight64's SquareClass raw values).
CLASSES = ".PNBRQKpnbrqk"
FILES = "abcdefgh"


@dataclass
class Record:
    id: str
    image: Path
    placement: str
    corners: np.ndarray | None  # 4x2, any order
    group: str  # game / session id — never split across train/test


def load_manifest(path: Path, root: Path | None = None) -> list[Record]:
    data = json.loads(Path(path).read_text())
    root = root or Path(path).parent
    out = []
    for r in data["images"]:
        corners = np.array(r["corners"], dtype=np.float32) if r.get("corners") else None
        out.append(Record(str(r["id"]), root / r["path"], r["placement"], corners, str(r.get("game_id", r.get("group", "0")))))
    return out


def placement_to_labels(placement: str) -> list[int]:
    """FEN placement -> 64 class ids in canonical order (a8..h8, ..., a1..h1)."""
    labels: list[int] = []
    for row in placement.split("/"):
        for ch in row:
            if ch.isdigit():
                labels += [0] * int(ch)
            else:
                labels.append(CLASSES.index(ch))
    assert len(labels) == 64, placement
    return labels


def labels_to_placement(labels) -> str:
    rows = []
    for r in range(8):
        row, empty = "", 0
        for c in range(8):
            ch = CLASSES[int(labels[r * 8 + c])]
            if ch == ".":
                empty += 1
            else:
                if empty:
                    row += str(empty)
                    empty = 0
                row += ch
        rows.append(row + (str(empty) if empty else ""))
    return "/".join(rows)


def order_corners(pts: np.ndarray) -> np.ndarray:
    """Clockwise from the top-left-most point (matches sight64's BoardCorners)."""
    c = pts.mean(axis=0)
    ang = np.arctan2(pts[:, 1] - c[1], pts[:, 0] - c[0])
    p = pts[np.argsort(ang)]
    start = int(np.argmin(p[:, 0] + p[:, 1]))
    return np.roll(p, -start, axis=0)


def chessred_corners_white_bottom(corners: np.ndarray) -> np.ndarray:
    """ChessReD labels corners relative to the board (a8 = top_left,
    h8 = top_right, h1 = bottom_right, a1 = bottom_left), so warping to
    [TL, TR, BR, BL] yields a top-down board with White at the bottom."""
    return corners.astype(np.float32)


def rectify(image: np.ndarray, corners_board_order: np.ndarray, size: int = 512, margin: float = 0.0) -> np.ndarray:
    """Warp a board (corners a8, h8, h1, a1) to a top-down square image."""
    span = 8 + 2 * margin
    s = size / span
    dst = np.array([[margin * s, margin * s], [(8 + margin) * s, margin * s],
                    [(8 + margin) * s, (8 + margin) * s], [margin * s, (8 + margin) * s]], dtype=np.float32)
    h = cv2.getPerspectiveTransform(corners_board_order.astype(np.float32), dst)
    return cv2.warpPerspective(image, h, (size, size), flags=cv2.INTER_LINEAR)


def square_crops(top_down: np.ndarray, out: int = 96, context: float = 0.5, up: float = 1.0) -> np.ndarray:
    """64 crops in canonical order. Each crop extends `up` squares above the
    square (pieces lean into the square behind them in perspective) and
    `context` squares sideways."""
    n = top_down.shape[0] / 8
    pad = int(n * 2)
    padded = cv2.copyMakeBorder(top_down, pad, pad, pad, pad, cv2.BORDER_CONSTANT)
    crops = []
    for r in range(8):
        for c in range(8):
            x0 = int(pad + (c - context / 2) * n)
            x1 = int(pad + (c + 1 + context / 2) * n)
            y0 = int(pad + (r - up) * n)
            y1 = int(pad + (r + 1) * n)
            crops.append(cv2.resize(padded[y0:y1, x0:x1], (out, out)))
    return np.stack(crops)
