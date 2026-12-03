# Technical decisions

Verified on 2026-12-02. "Measured" means measured in this repository on an
Apple M4 Pro; anything else is cited from its source.

## Stockfish 19 (chess engine)

* **Version:** `sf_19`, released 2026-09-05 (GitHub releases API; the only
  newer tag, `stockfish-dev-20261130`, is a pre-release). Official source is
  vendored unmodified under `engine/CStockfish/stockfish`.
* **Network:** `nn-1a298aa575a0.nnue` (98.5 MB), named by `EvalFileDefaultName`
  in `evaluate.h`; SHA-256 prefix verified by `scripts/fetch_nnue.sh` and
  again in Swift before the engine starts (Stockfish calls `exit()` if its
  network fails to load, which would kill the app).
* **Integration:** iOS cannot launch external executables, so Stockfish is
  compiled into the app. `StockfishBridge.cpp` runs the unmodified
  `UCIEngine::loop()` on its own thread (8 MB stack, as Stockfish uses) and
  swaps `std::cin`/`std::cout` stream buffers for a blocking input queue and
  a line callback. Swift speaks plain UCI, so the integration survives engine
  updates without touching engine internals.
* **Build flags:** `-O3 -DUSE_POPCNT -DUSE_NEON=8 -DIS_64BIT -DNDEBUG
  -DNNUE_EMBEDDING_OFF`. Dot-product (`USE_NEON_DOTPROD`) is **off** so one
  build runs on every iOS 17.2 device; enabling it for A13+ is a measured
  follow-up. No LTO/PGO.
* **Alternatives:** chesskit-engine / other wrappers (extra dependency on
  someone else's Stockfish build), running Stockfish via WebAssembly
  (slower), a remote engine (violates offline-first).
* **Measured (M4 Pro, macOS):** 1.35 M nodes/s on 1 thread, 2.8 M on 2,
  ~6 M on 4; depth 20 from the start position in 0.28–0.50 s; a new position
  pre-empts a 20 s search and returns a result in ~1 ms.
  `benchmarks/results/engine-m4pro.txt`.
* **License:** GPL-3.0. Distributing an app that links Stockfish means
  distributing the app under GPL-3.0-compatible terms with source available.
  The project author must choose the project license accordingly.
* **Limits:** no Syzygy tablebases bundled (multi-GB); the UCI
  `SyzygyPath` option works if the user places tablebases on device.

## Chess rules

* **Decision:** a small, native Swift rules engine (`ios/Sight64/Core/Chess`)
  with legal move generation, SAN, FEN, PGN and repetition — validated by
  **perft** against the published node counts for six standard test positions
  (start d4 = 197,281; Kiwipete d3 = 97,862; …) plus castling, en passant,
  promotion and mate/stalemate tests.
* **Alternatives:** chesskit-swift (MIT, actively maintained). Rejected to
  avoid an API surface that wasn't verified here and because the transition
  matcher needs raw successor generation over many hypotheses.
* **Measured:** 3–5 M perft nodes/s (release). Fast enough to score every
  legal move and the best two-ply continuations for each recognition.

## Piece recognition: ChessQueries (ChessQ V6 Lite / Nano)

* **Source:** [ChessQueries](https://github.com/JSeytre/chessqueries) —
  paper arXiv:2608.30762 — and its Core ML releases on Hugging Face
  (`joelseytre/chessq-lite`). Packages pinned by revision and SHA-256:
  * Nano V6: `cq-nano-384-v6-coreml-fp16-r1` (MobileNetV4-Conv-M, 12 M params, 384², 23.3 MB zip)
  * Lite V6: `cq-vit-s-644-v6-seed1-coreml-fp16-r1` (ViT-S/14, 32 M params, 644², 62.8 MB zip, also predicts viewing direction)
* **Why:** a structured whole-board predictor with 64 learned square queries
  is exactly the right output for chess (64 × 13 classes), and the measured
  exact-board accuracy on held-out ChessReD photos is 99.7% (Lite). It also
  ships official Core ML packages, so no conversion risk.
* **Preprocessing:** implemented exactly per the published manifest — RGB,
  EXIF applied, antialiased bilinear (triangle filter) resize to N×N in
  float32 without aspect preservation, ImageNet mean/std, NCHW. Output arrays
  are read honouring `MLMultiArray.strides` (ignoring strides produced
  garbage during development).
* **License — important:** code and weights are **PolyForm Noncommercial
  1.0.0**; the README states commercial use is not licensed. sight64 does
  not bundle or redistribute them: `scripts/fetch_models.sh` downloads them
  only after `--accept-noncommercial-license`, and the app labels them as
  noncommercial. For commercial distribution, use the square classifier
  below (or obtain permission).
* **Alternatives evaluated (by reading their published results, not re-run):**
  ChessCog (Wölflein & Arandjelović; geometric board detection + CNN
  occupancy/piece classifiers, trained on synthetic renders), ChessReD
  baselines (ResNeXt whole-board classification), YOLO-family piece
  detectors (need a separate square assignment step and are weak on
  occluded back ranks). The ChessQueries paper reports higher exact-board
  accuracy than these on ChessReD; I verified ChessQ's numbers on held-out
  data here but did **not** re-run the alternatives.

## Board detection (sight64's own, no ML)

* **Approach:** ChESS X-corner response (Bennett & Lasenby 2014) at three
  ring radii → RANSAC fit of a projective integer lattice grown from a
  seed cell → Gauss basis reduction → photometric de-shearing (choose the
  unimodular basis whose cells alternate light/dark) → enumerate every 8×8
  window consistent with the visible lattice (pieces hide outer rows) → score
  each window by lattice support, inner checker alternation, *absence* of
  alternation outside, and board-edge corners. Apple Vision rectangle
  detection adds candidates. Deterministic RNG.
* **Why own:** no license constraints, ~30 ms per frame, needed anyway to
  crop for Nano, to rectify squares for change detection, and to draw
  overlays.
* **Measured:** 92–94% of real photos with all corners within half a square.

## Temporal tracking

A pure state machine (`TemporalTracker`) fed by cheap per-frame evidence
(scene motion and per-square change on the rectified board). It requests a
recognition only after the scene has been still for `settleTime` (0.45 s)
and commits a move only when `confirmationsRequired` (2) consecutive
recognitions pick the same *legal* transition. Lifted pieces, illegal
appearances and contradictions produce a review prompt, never a commit.

## Meta Wearables Device Access Toolkit

* **Version:** 1.1.0 (tag, 2026-11-20). Requirements per Meta's docs:
  Xcode 26.4+, Swift 6.3+, iOS 17.2+.
* **Used modules:** `MWDATCore`, `MWDATCamera`, experimental `MWDATInputs`,
  and `MWDATMockDevice` (DEBUG only).
* **Findings:** see `META_ADVENTURER_SETUP.md`. In short: the Adventurer is
  not named in the SDK's supported-device list; Action Button presses arrive
  only via the experimental Inputs module as one generic event type, in
  dev/beta release channels only.

## iOS stack

Swift 6 language mode, SwiftUI with Observation, AVFoundation capture
(`alwaysDiscardsLateVideoFrames`), Core Image/ImageIO conversion, Core ML,
Vision (rectangles), Accelerate, AVSpeechSynthesizer. Core logic lives in a
Swift package (`Sight64Core`, `Sight64UI`) that also builds for macOS, so it
compiles and is tested without Xcode. Minimum iOS 17.2 (Meta SDK minimum).

## Python research stack (`vision-research/`)

Python 3.12, torch 2.15.0, torchvision 0.29.2, onnxruntime 1.32.0,
coremltools 9.0, OpenCV 5.1.0, python-chess 1.11.2. coremltools 9.0 is tested
up to torch 2.7, so pin torch 2.7 for exports.

## Rejected / deferred

* A vision-language model as the source of truth for positions — rejected
  (unverifiable); could be an opt-in debugging aid later.
* Cloud inference — rejected for privacy and offline use.
* Syzygy bundling — too large; optional local path only.
