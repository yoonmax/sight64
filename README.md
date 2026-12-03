# sight64

Real-time chessboard recognition and intelligent analysis for iPhone and Meta Adventurer glasses.

<p>
<img src="docs/screenshots/03-analysis-dark.png" width="260" alt="sight64 analysis screen: a real photo with the detected board, the reconstructed position and Stockfish's recommended move Ng5">
<img src="docs/screenshots/02-confirm-light.png" width="260" alt="Position confirmation sheet">
<img src="docs/screenshots/01-home-dark.png" width="260" alt="Home screen">
</p>

<sub>Screenshots are offscreen renders of the real SwiftUI screens running on macOS (`sight64-mac --snapshot`), driven by a real ChessReD photo through the real pipeline, recogniser and Stockfish 19. They are not iPhone captures. No demo video exists yet.</sub>

Point a camera at a physical board. sight64 finds the board, reads the
pieces, checks the position against the rules, and gives you Stockfish's
move in a short spoken phrase ("Knight to f3"). After you confirm the
starting position, it follows the game move by move, and it never
recommends a move from a position it hasn't verified.

## Status

| | |
|---|---|
| **Works without glasses (verified on macOS)** | Chess rules (perft-verified), Stockfish 19 in-process, board detection, ChessQ recognition, temporal move tracking, analysis coordinator, speech, history/PGN/FEN, the SwiftUI screens. 75 Swift tests + 3 Python tests pass. |
| **Written, not yet built** | The iOS app target and Meta DAT integration. This machine has only the Command Line Tools, so no Xcode, iOS SDK or Simulator: nothing iOS-specific has been compiled or run. |
| **Tested with simulated glasses** | **Not yet.** Mock Device Kit integration is written against the DAT 1.1 API but needs Xcode to run. The in-app simulated Action Button (hardware-neutral) is unit-tested. |
| **Awaiting physical hardware** | Everything on [docs/HARDWARE_TEST_CHECKLIST.md](docs/HARDWARE_TEST_CHECKLIST.md): Adventurer connection, stream, Action Button, glasses audio, iPhone latency, battery, thermal. |

## Features

* **Five camera sources, one pipeline:** iPhone camera, photo import,
  recorded video (pause, seek, frame step), Meta glasses, and simulated
  glasses (Meta Mock Device Kit).
* **Board localization from any angle:** ChESS X-corners, RANSAC
  projective lattice and scored 8×8 windows. Overlay shows outline, grid,
  corners and confidence; corners can be dragged by hand.
* **Piece recognition:** ChessQ V6 Lite (whole frame, also predicts
  viewing direction) and ChessQ V6 Nano (board crop, ~10 ms on an M4 Pro),
  with per-square confidence and uncertain squares flagged for review.
* **Orientation:** from occupancy agreement, square colour, model viewing
  direction and the previous orientation. You're asked when it's uncertain.
* **Temporal tracking:** a state machine (NO_BOARD … POSITION_UNCERTAIN)
  that waits for the scene to settle and commits a move only when two
  consecutive recognitions match the same **legal** transition. Handles
  captures, castling, en passant and promotions (including asking which
  piece when only occupancy is known). Lifted pieces and impossible changes
  trigger a review instead of a commit.
* **Complete FEN state:** side to move, castling and en passant come from the
  move history. For a mid-game photo you're asked for them; nothing is guessed.
* **Stockfish 19** compiled into the app: Fast / Balanced / Deep / Review
  profiles, MultiPV, mate scores, WDL, cancellation, configurable threads and
  hash. All evaluations are stored from White's perspective.
* **Versioned analysis:** each verified position gets an ID, and results
  for older positions are dropped and never spoken.
* **Speech:** concise phrases, repeat, mute, rate, voice and volume; stale
  speech is cut off; current audio route shown.
* **Modes:** on request, practice (analyze every new position), puzzle
  (play your move first), post-game review (mistakes, blunders, missed mates).
* **History:** move list with camera/manual source and confidence, replay,
  PGN/FEN export, saved sessions.
* **Privacy:** on-device only, no recording, opt-in example saving.

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Core logic is a Swift
package (`Sight64Core`, `Sight64UI`) that builds for iOS **and** macOS. The
iOS app target (`ios/project.yml`) adds Meta's SDK.

```
engine/CStockfish        Stockfish 19 source (unmodified) + C bridge
ios/Sight64/Core         Chess · Vision · Engine · Camera · Wearables · Audio · Persistence
ios/Sight64/UI           SwiftUI screens + design system
ios/Sight64/App          iOS app: @main, Meta DAT integration, Info.plist, assets
ios/Sight64Tests         Swift Testing suites (run on macOS)
tools/sight64-bench      engine/vision benchmarks
tools/Sight64Mac         macOS harness + screenshot renderer
vision-research/         Python: dataset prep, validation, training, ONNX/Core ML export, benchmarks
docs/                    decisions, benchmarks, Meta setup, hardware checklist
```

## Computer-vision pipeline

1. **Acquisition.** Newest-frame-only streams, so slow frames are dropped, not queued.
2. **Conversion.** Frames converted to RGBA at ≤ 1280 px.
3. **Board localization.** Lattice detector plus Vision rectangles (~30 ms on an M4 Pro).
4. **Rectification and per-square change.** Cheap per-square measurements run on every frame.
5. **Tracker.** Recognition is requested only after the board has settled.
6. **Recognition.** Lite runs to establish a position, Nano while tracking.
7. **Legal-transition matching.** Every legal move (plus the best 2-ply continuations) is scored against per-square probabilities.
8. **Confirmation.** A move needs two agreeing recognitions, or user confirmation.
9. **Analysis.** Stockfish runs, tied to the state ID.

## Results (measured)

Apple M4 Pro, macOS 26.7.3, held-out ChessReD2K photos. Full tables and caveats: [docs/VISION_BENCHMARKS.md](docs/VISION_BENCHMARKS.md).

| | test (306) | val (330, untuned) |
|---|---:|---:|
| Board corners within ½ square | 94.1% | 92.4% |
| Exact board, ChessQ Lite, full image | 99.7% | 99.7% |
| Exact board, ChessQ Nano, sight64-detected crop | 97.4% | 92.1% |
| Lite / Nano model latency (median) | 52 / 11 ms | 63 / 10 ms |

These are in-domain numbers (same board and pieces that ChessQ trained on,
different games). First-person and other-set accuracy is not yet measured.

Stockfish 19 on the same Mac: 1.35 M nodes/s on 1 thread, about 6 M nodes/s on
4 threads. A new position pre-empts a running search in about 1 ms
([engine results](benchmarks/results/engine-m4pro.txt)).

## Versions

* **Stockfish 19** (`sf_19`, 2026-09-05), network `nn-1a298aa575a0.nnue`
* **Meta Wearables Device Access Toolkit 1.1.0** (2026-11-20)
* **ChessQ V6** Nano `cq-nano-384-v6-coreml-fp16-r1`, Lite `cq-vit-s-644-v6-seed1-coreml-fp16-r1`
* iOS 17.2+, Swift 6 language mode; Xcode 26.4+ required for the Meta SDK

## Installation

```bash
scripts/fetch_nnue.sh                                     # Stockfish network (98.5 MB, checksum-verified)
scripts/fetch_models.sh --accept-noncommercial-license    # ChessQ models (noncommercial license)
```

### macOS (no Xcode needed)

```bash
scripts/test.sh                      # build + run all Swift tests
scripts/build.sh -c release          # build everything
.build/release/sight64-bench engine  # engine benchmark
.build/release/sight64-mac           # run the app UI on the Mac (photo, video and Mac camera sources)
```

With only the Command Line Tools installed, the scripts pick a macOS 26.x
SDK, because the macOS 27 SDK needs SwiftUI macro plugins that ship only with Xcode.

### Xcode and iPhone

```bash
brew install xcodegen
cd ios && xcodegen generate && open sight64.xcodeproj
```

Select your team under Signing & Capabilities and run on an iPhone (iOS 17.2+).
Camera, Bluetooth and local-network prompts appear when first needed.

### Running without glasses

Use the iPhone camera, a photo, or a recorded video. In a DEBUG build,
**Simulated glasses** uses Meta's Mock Device Kit. Put an HEVC `.mp4` of a
real board at `sample-data/mock-board.mp4` to feed it through the simulated
glasses' camera. Settings ▸ Developer mode shows a simulated **Action Button**
and per-stage timings.

### Action Button

Through Meta's experimental Inputs module (dev/beta channels, capability
approval required), the Action Button sends one generic press, mapped to
**Analyze position** by default. Double and long presses are not reported by
the SDK. Details: [docs/META_ADVENTURER_SETUP.md](docs/META_ADVENTURER_SETUP.md).

## Training and benchmarks

```bash
cd vision-research
uv venv --python 3.12 .venv && source .venv/bin/activate && uv pip install -r requirements.txt
python datasets/prepare_chessred.py --split chessred2k/test      # after downloading ChessReD2K
python datasets/validate_labels.py datasets/chessred/manifest-chessred2k-test.json --against datasets/chessred/manifest-chessred2k-train.json
python training/train_square_classifier.py --config configs/square_classifier.yaml
python conversion/export_coreml.py runs/square_classifier/<run>/best.pt --quantize fp16
python benchmarks/bench_coreml.py ../models/cq-nano-384-v6-coreml-fp16-r1.mlpackage --shape 1,3,384,384
pytest -q tests
```

Images you save in the app (opt-in) can be imported with `datasets/import_sight64.py`.
Splits are by session, so near-duplicate frames from one session never end up in both train and test.

## Known limitations

* The iOS app and Meta integration have not been compiled yet; expect small fixes on the first Xcode build.
* The Adventurer isn't named in DAT 1.1's supported-device list.
* Accuracy is measured on one board/piece set (ChessReD). First-person,
  low-light and other piece sets are unmeasured.
* The model-free change detector is weak for low-contrast pieces (e.g.
  white on light squares); recognition still decides moves, but a missed
  trigger delays detection until the next change.
* ChessQ is noncommercial-only. sight64's own classifier pipeline exists but no model has been trained yet.
* Stockfish is built without NEON dot-product, LTO or PGO, which leaves performance unused on newer chips.

## Fair play

sight64 is for personal study, puzzles, practice against computers,
post-game analysis, explicitly agreed engine-assisted games, and research
and accessibility work. Don't use it where engine assistance isn't allowed. It has no stealth or hidden modes.

## Hardware setup checklist

[docs/HARDWARE_TEST_CHECKLIST.md](docs/HARDWARE_TEST_CHECKLIST.md)

## License

sight64 is licensed under the **GNU General Public License v3.0** (see
[LICENSE](LICENSE)), the same license as the Stockfish engine it includes.
The ChessQ models are licensed separately under PolyForm Noncommercial and
are not bundled.
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
