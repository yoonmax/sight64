#!/usr/bin/env bash
# Downloads the official NNUE network for the bundled Stockfish release and
# verifies it. Stockfish names each network nn-<first 12 hex of SHA-256>.nnue,
# so the name itself is the checksum.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="$(sed -n 's/^#define EvalFileDefaultName "\(.*\)"/\1/p' engine/CStockfish/stockfish/src/evaluate.h)"
DEST="engine/nnue/$NAME"
mkdir -p engine/nnue

if [[ ! -f "$DEST" ]]; then
  echo "Downloading $NAME from tests.stockfishchess.org"
  curl -fL --retry 3 -o "$DEST.part" "https://tests.stockfishchess.org/api/nn/$NAME"
  mv "$DEST.part" "$DEST"
fi

EXPECTED="${NAME:3:12}"
ACTUAL="$(shasum -a 256 "$DEST" | cut -c1-12)"
if [[ "$EXPECTED" != "$ACTUAL" ]]; then
  echo "Checksum mismatch for $NAME: expected $EXPECTED, got $ACTUAL" >&2
  rm -f "$DEST"
  exit 1
fi
echo "OK: $DEST ($ACTUAL)"
