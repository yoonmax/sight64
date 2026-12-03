#!/usr/bin/env bash
# Runs the sight64 Swift test suite on macOS.
#
# With full Xcode installed, plain `swift test` works. With only the Command
# Line Tools, Swift Testing's macro plugin and framework live in non-default
# locations, so this script passes them explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f engine/nnue/nn-1a298aa575a0.nnue ]]; then
  echo "NNUE network missing — running scripts/fetch_nnue.sh" >&2
  scripts/fetch_nnue.sh
fi

DEV_DIR="$(xcode-select -p)"
EXTRA=()
if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
  EXTRA+=(-Xswiftc -plugin-path -Xswiftc "$DEV_DIR/usr/lib/swift/host/plugins/testing")
  EXTRA+=(-Xswiftc -F -Xswiftc "$DEV_DIR/Library/Developer/Frameworks")
  EXTRA+=(-Xlinker -rpath -Xlinker "$DEV_DIR/Library/Developer/Frameworks")
  # The Command Line Tools lack SwiftUI's macro plugin, which the macOS 27 SDK
  # needs for @State. Fall back to an installed macOS 26.x SDK.
  SDK26="$(ls -d "$DEV_DIR"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)"
  if [[ -n "$SDK26" ]]; then EXTRA+=(--sdk "$SDK26"); fi
fi

swift test "${EXTRA[@]}" "$@"
