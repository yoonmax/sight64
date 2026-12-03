"""Builds compact evaluation manifests from the ChessReD annotations.

ChessReD (Masouris & van Gemert, 2023) is released under CC BY 4.0:
https://data.4tu.nl/datasets/99b5c721-280b-450b-b058-b2900b69a90f

Output: one JSON per split with, for each image, the relative image path,
the ground-truth piece placement (FEN field 1), board corners when
annotated, camera model and game id. Game ids are kept so evaluations can
be grouped and so no game appears in more than one split.

Usage:
    python prepare_chessred.py --root datasets/chessred --split chessred2k/test
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import chess

# ChessReD category id -> python-chess piece symbol (12 = empty).
CATEGORY_TO_SYMBOL = {
    0: "P", 1: "R", 2: "N", 3: "B", 4: "Q", 5: "K",
    6: "p", 7: "r", 8: "n", 9: "b", 10: "q", 11: "k",
}


def placement_for(pieces: list[dict]) -> str:
    board = chess.BaseBoard.empty()
    for p in pieces:
        symbol = CATEGORY_TO_SYMBOL.get(p["category_id"])
        if symbol is None:
            continue
        square = chess.parse_square(p["chessboard_position"])
        if board.piece_at(square) is not None:
            raise ValueError(f"duplicate piece on {p['chessboard_position']} (image {p['image_id']})")
        board.set_piece_at(square, chess.Piece.from_symbol(symbol))
    return board.board_fen()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", type=Path, default=Path(__file__).parent / "chessred")
    ap.add_argument("--split", default="chessred2k/test",
                    help="train | val | test | chessred2k/train | chessred2k/val | chessred2k/test")
    ap.add_argument("--out", type=Path)
    args = ap.parse_args()

    ann = json.loads((args.root / "annotations.json").read_text())
    splits = ann["splits"]
    if "/" in args.split:
        outer, inner = args.split.split("/")
        ids = splits[outer][inner]["image_ids"]
    else:
        ids = splits[args.split]["image_ids"]
    wanted = set(ids)

    images = {im["id"]: im for im in ann["images"] if im["id"] in wanted}
    pieces: dict[int, list[dict]] = {i: [] for i in wanted}
    for p in ann["annotations"]["pieces"]:
        if p["image_id"] in wanted:
            pieces[p["image_id"]].append(p)
    corners = {c["image_id"]: c["corners"] for c in ann["annotations"]["corners"] if c["image_id"] in wanted}

    records = []
    for image_id in sorted(wanted):
        im = images[image_id]
        rec = {
            "id": image_id,
            "path": im["path"],
            "width": im["width"],
            "height": im["height"],
            "camera": im.get("camera"),
            "game_id": im["game_id"],
            "move_id": im["move_id"],
            "placement": placement_for(pieces[image_id]),
        }
        if image_id in corners:
            c = corners[image_id]
            rec["corners"] = [c["top_left"], c["top_right"], c["bottom_right"], c["bottom_left"]]
        records.append(rec)

    out = args.out or args.root / f"manifest-{args.split.replace('/', '-')}.json"
    out.write_text(json.dumps({"split": args.split, "count": len(records), "images": records}, indent=1))
    games = sorted({r["game_id"] for r in records})
    print(f"wrote {len(records)} records from games {games} -> {out}")


if __name__ == "__main__":
    main()
