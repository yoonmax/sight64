import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common import labels_to_placement, order_corners, placement_to_labels, rectify, square_crops  # noqa: E402

START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"


def test_placement_round_trip():
    labels = placement_to_labels(START)
    assert len(labels) == 64
    assert labels[0] == ".PNBRQKpnbrqk".index("r")  # a8
    assert labels[63] == ".PNBRQKpnbrqk".index("R")  # h1
    assert labels_to_placement(labels) == START


def test_order_corners_clockwise_from_top_left():
    pts = np.array([[500, 500], [0, 0], [500, 0], [0, 500]], dtype=np.float32)
    assert order_corners(pts).tolist() == [[0, 0], [500, 0], [500, 500], [0, 500]]


def test_rectify_and_crops_shapes():
    img = np.zeros((600, 800, 3), dtype=np.uint8)
    corners = np.array([[100, 100], [700, 120], [680, 560], [120, 540]], dtype=np.float32)
    top = rectify(img, corners, size=256)
    assert top.shape == (256, 256, 3)
    crops = square_crops(top, out=48)
    assert crops.shape == (64, 48, 48, 3)
