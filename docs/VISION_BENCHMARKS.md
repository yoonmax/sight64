# Vision benchmarks

Every number on this page was measured by `sight64-bench` (the same Swift
code the app runs) on **2026-12-02** on an **Apple M4 Pro (14 cores), macOS
26.7.3**, Core ML compute units `.cpuAndGPU`. Raw per-image results are in
`benchmarks/results/`. Mac latencies are **not** iPhone latencies; iPhone and
Meta-glasses numbers are still unmeasured (see `HARDWARE_TEST_CHECKLIST.md`).

## Dataset

[ChessReD](https://data.4tu.nl/datasets/99b5c721-280b-450b-b058-b2900b69a90f)
(Masouris & van Gemert 2023, CC BY 4.0) — real smartphone photos of one
physical board and piece set, 3072×3072, many viewing angles. The
**ChessReD2K** subset has board-corner labels. Splits are by game, and
`vision-research/datasets/validate_labels.py` confirms no shared games and
**0 near-duplicate frames** (dHash ≤ 10) between train and test.

| Split | Images | Games |
|---|---:|---|
| ChessReD2K test | 306 | 0, 33, 76 |
| ChessReD2K val | 330 | 6, 47, 58 |

**Caveats that matter:**

* ChessQ models were trained on ChessReD's *training* split (plus other data).
  These test/val games were held out from that split, but the board, pieces,
  room and cameras are the same, so this is an **in-domain** benchmark. It
  says nothing yet about first-person glasses footage, other piece sets, or
  low light.
* I tuned the board detector while inspecting test-split images 0–40.
  The **val split was never used for tuning** and is the fairer number.

Reproduce:

```bash
python vision-research/datasets/prepare_chessred.py --split chessred2k/test
swift build -c release --product sight64-bench   # or scripts/build.sh -c release …
.build/release/sight64-bench chessred vision-research/datasets/chessred/manifest-chessred2k-test.json \
    --root vision-research/datasets/chessred --out benchmarks/results/chessred2k-test.json
```

## Board localization (sight64's own detector, no ML)

ChESS X-corners → RANSAC projective lattice → basis reduction + photometric
de-shearing → scored 8×8 windows (+ Apple Vision rectangles as extra
candidates). "Correct" = all four corners within half a square of the label.

| Split | Board found | All corners ≤ 0.5 square | Median corner error | p90 corner error | Median time |
|---|---:|---:|---:|---:|---:|
| test (tuned on 0–40) | 303/306 | **288/306 (94.1%)** | 0.08 sq | 0.16 sq | 29.9 ms |
| val (untuned) | 330/330 | **305/330 (92.4%)** | 0.08 sq | 0.21 sq | 30.1 ms |

Failure patterns seen: very low side views where the far ranks compress into
a few pixels (lattice extrapolates poorly), and boards whose printed border
also produces X-corners, shifting the 8×8 window by one square. The detector
reports a low confidence in most failures (e.g. 0.05 on test image 3924 at
full resolution); the app shows that confidence and lets the user drag the
corners.

## Piece recognition — exact full-board accuracy

Exact board = all 64 squares right. Per-square accuracy is shown only as a
secondary number: 63/64 is still the wrong position.

| Variant | Split | Exact boards | Mean squares correct | Occupancy exact | Median latency | p90 |
|---|---|---:|---:|---:|---:|---:|
| ChessQ Lite V6, full image (644²) | test | **305/306 (99.7%)** | 63.99 | 99.7% | 52.0 ms | 52.7 ms |
| ChessQ Lite V6, full image | val | **329/330 (99.7%)** | 64.00 | 100.0% | 62.5 ms | 66.4 ms |
| ChessQ Lite V6, detected-board crop | test | 301/303 (99.3%) | 63.99 | 99.3% | 45.9 ms | 48.8 ms |
| ChessQ Lite V6, detected-board crop | val | 323/330 (97.9%) | 63.65 | 98.2% | 45.5 ms | 49.2 ms |
| ChessQ Nano V6, ground-truth crop (384²) | test | 296/306 (96.7%) | 63.92 | 99.3% | 10.5 ms | 12.7 ms |
| ChessQ Nano V6, ground-truth crop | val | 308/330 (93.3%) | 63.69 | 95.5% | 10.4 ms | 13.0 ms |
| ChessQ Nano V6, **sight64-detected** crop | test | 295/303 (97.4%) | 63.86 | 99.0% | 10.7 ms | 12.9 ms |
| ChessQ Nano V6, **sight64-detected** crop | val | 304/330 (92.1%) | 63.24 | 94.2% | 10.4 ms | 13.3 ms |

Latency is model prediction only (preprocessing excluded, warm model).
Full-pipeline stage timings are shown live in the app's diagnostics panel.

Of the 26 val images Nano got wrong on detected crops, 9 had a bad board
detection; the rest were recognition errors.

## False position confirmation

How often a confident claim is wrong — the failure that matters most.

| Variant | Split | Board confidence ≥ 0.95: claimed | wrong | rate |
|---|---|---:|---:|---:|
| Lite full image | test | 305/306 | 0 | 0.0% |
| Lite full image | val | 328/330 | 1 | 0.3% |
| Nano detected crop | test | 290/303 | 3 | 1.0% |
| Nano detected crop | val | 299/330 | 8 | 2.7% |

The one confident Lite error on val (image 832) had board confidence 0.985
and 63/64 squares right. **Model confidence alone is not a safe gate.**
sight64 therefore never acts on a single recognition: a calibration is
confirmed by the user, and during tracking a move is committed only if a
*legal* transition from the verified position explains the observation,
twice in a row, on settled frames.

## Model selection

| | ChessQ Lite V6 | ChessQ Nano V6 |
|---|---|---|
| Role in sight64 | establishing / re-establishing a position (calibration, "Read board") | tracking moves after a verified position |
| Input | whole frame, no crop needed; predicts viewing direction | tight board crop from sight64's detector |
| Accuracy here | 99.7% exact | 92–97% exact |
| Mac latency | ~52–63 ms | ~10–11 ms |

Rationale: the expensive model runs only when there's no verified state; the
fast one runs only when the tracker sees a settled change, and its output
is filtered through legal-move matching, where a single misread square
rarely changes which legal move wins (see `TransitionMatcherTests`).

## Not yet measured (needs hardware or more data)

* iPhone latency, memory, thermal behaviour (Core ML on A-series / ANE).
* Meta glasses stream (resolution delivered by the SDK, transfer delay).
* First-person footage, other piece sets, low light, motion blur.
* sight64's own commercially licensable square classifier: the training
  pipeline runs (1-epoch smoke test), but no trained model has been evaluated.
