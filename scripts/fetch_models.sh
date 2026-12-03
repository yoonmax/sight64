#!/usr/bin/env bash
# Downloads the ChessQ V6 Core ML models used for piece recognition and
# verifies their SHA-256 against the published release manifests.
#
# The ChessQueries code and weights are licensed under PolyForm
# Noncommercial 1.0.0 (https://polyformproject.org/licenses/noncommercial/1.0.0).
# They are NOT bundled with sight64. Run this only for personal,
# noncommercial use, and pass --accept-noncommercial-license to confirm.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" != "--accept-noncommercial-license" ]]; then
  cat <<MSG
ChessQ models are licensed for NONCOMMERCIAL use only (PolyForm Noncommercial 1.0.0).
Required Notice: Copyright (c) 2026 the chessqueries authors.
Re-run with --accept-noncommercial-license to download them.
MSG
  exit 1
fi

mkdir -p models
fetch() {
  local name="$1" url="$2" sha="$3"
  if [[ ! -d "models/$name.mlpackage" ]]; then
    echo "Downloading $name"
    curl -fL --retry 3 -o "models/$name.zip" "$url"
    local actual; actual="$(shasum -a 256 "models/$name.zip" | cut -d' ' -f1)"
    if [[ "$actual" != "$sha" ]]; then echo "SHA-256 mismatch for $name" >&2; rm -f "models/$name.zip"; exit 1; fi
    (cd models && unzip -q -o "$name.zip" && rm "$name.zip")
  fi
  echo "OK: models/$name.mlpackage"
}

fetch cq-nano-384-v6-coreml-fp16-r1 \
  "https://huggingface.co/joelseytre/chessq-lite/resolve/b1d9bbe8ec5b095c50abf0c10de1b39e40692b45/cq-nano-384-v6-coreml-fp16-r1.mlpackage.zip" \
  7bd7f82aa8d62eecec9b37d2f45005f6ed17893ee5b9420836dca714ae4213dd
fetch cq-vit-s-644-v6-seed1-coreml-fp16-r1 \
  "https://huggingface.co/joelseytre/chessq-lite/resolve/c1282a7ccef046aa82b7d44a26cb8e29d991e4c1/cq-vit-s-644-v6-seed1-coreml-fp16-r1.mlpackage.zip" \
  e8ea35de2ab3c381ecec8f024a344dcb4bbedd110df782fe1c6d50cbaa2bd2e2
for f in LICENSE NOTICE NOTICE-Nano LICENSE-DINOv2 LICENSE-MobileNetV4; do
  curl -fsL -o "models/$f" "https://huggingface.co/joelseytre/chessq-lite/resolve/main/$f"
done
echo "License files saved in models/."
