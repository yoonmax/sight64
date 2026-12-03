#!/usr/bin/env bash
# Builds the sight64 package (core, UI, tools) on macOS. Pass extra swift
# build flags, e.g. `scripts/build.sh -c release`.
set -euo pipefail
cd "$(dirname "$0")/.."
DEV_DIR="$(xcode-select -p)"
EXTRA=()
if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
  SDK26="$(ls -d "$DEV_DIR"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)"
  if [[ -n "$SDK26" ]]; then EXTRA+=(--sdk "$SDK26"); fi
fi
swift build "${EXTRA[@]}" "$@"
