# Hardware test checklist

Status key: ☐ not yet tested · ✅ passed · ❌ failed. **Every item is ☐ —
unverified — until it has been run on real hardware.** Record device model,
iOS version, glasses firmware, Meta AI version and sight64 build for each run.

## 0. Build

- ☐ `xcodegen generate` and Xcode build succeed with DAT 1.1.0 (fix any API drift in `ios/Sight64/App/Meta/*`)
- ☐ App launches on iPhone; Stockfish starts (Home shows "Stockfish 19")
- ☐ ChessQ models load (Settings ▸ Recognition shows both "Installed")

## 1. iPhone camera (no glasses)

- ☐ Live preview, board outline and grid track a real board
- ☐ "Read board" proposes the correct position; correction sheet works
- ☐ Moves played on the board are committed (normal, capture, castling, en passant, promotion)
- ☐ Lifting and holding a piece does **not** commit a move
- ☐ Hand over the board shows "Hand over the board"; no recommendation is spoken
- ☐ iPhone latency per stage (diagnostics) — record median/p90
- ☐ Thermal state after 20 minutes of practice mode

## 2. Physical glasses connection

- ☐ Registration with Meta AI completes; callback returns to sight64
- ☐ Glasses appear via `AutoDeviceSelector` (Adventurer supported by DAT 1.1?)
- ☐ Camera permission flow (allow once / allow always)
- ☐ Session states shown correctly: starting, started, paused (touchpad tap), stopped
- ☐ Doff / fold / walk out of range → "Disconnected", no crash, restart works

## 3. Live camera streaming

- ☐ Delivered stream resolution and fps for low / medium / high (record measured values)
- ☐ Transfer delay glasses → phone
- ☐ Bandwidth fallback behaviour

## 4. Real board detection from first-person view

- ☐ Seated eye-level view: board found, corners correct
- ☐ Head motion: tracker waits for stability; no false moves
- ☐ Exact-board accuracy on ≥ 50 first-person frames (fill in VISION_BENCHMARKS.md)
- ☐ Move-tracking accuracy over a full game (moves committed / missed / wrong)

## 5. Audio output

- ☐ Speech plays through the glasses' open-ear speakers during an active session (record the route name shown)
- ☐ Speech interruption by calls / Siri; resumes correctly
- ☐ Outdated recommendations are cut off when a new move is confirmed

## 6. Action Button

- ☐ Inputs capability approved in Wearables Developer Center
- ☐ Generic Action Button press arrives as `.button(.action, source: .actionButton)`
- ☐ Press triggers "Analyze position"; spoken result arrives
- ☐ Does a press pause/interrupt the camera stream?
- ☐ Experimental timing-derived double press: reliability over 50 attempts
- ☐ Capture button: does a press also take a glasses photo during a session?

## 7. Session interruption

- ☐ App to background → camera stops and glasses session ends
- ☐ Return to foreground → user can restart cleanly
- ☐ Phone call during a session

## 8. Battery and thermal

- ☐ Glasses battery drain per 10 minutes of streaming (low / medium)
- ☐ iPhone battery drain per 10 minutes
- ☐ `thermalHot` / `batteryLow` / `peakPowerLimit` surfaced correctly

## 9. Extended session

- ☐ 60-minute practice game: no memory growth (Instruments), no crashes
- ☐ Saved session, PGN and FEN exports correct
