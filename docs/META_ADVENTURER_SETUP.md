# Meta Adventurer setup

> **Status: awaiting physical hardware.** Everything below is derived from
> Meta's Wearables Device Access Toolkit (DAT) **1.1.0** documentation and
> sample code as of 2026-12-02. None of it has been verified on Adventurer
> glasses.

## Model and SDK compatibility

* Glasses: **Meta Adventurer, Gen 3** (integrated camera, open-ear audio,
  dedicated Action Button).
* SDK: [meta-wearables-dat-ios](https://github.com/meta/meta-wearables-dat-ios) **1.1.0**.
* The SDK's hardware list names Ray-Ban Meta (Gen 1/2), Ray-Ban Meta Optics,
  "Meta glasses", Meta Ray-Ban Display, Oakley Meta HSTN and Oakley Meta
  Vanguard. **The Adventurer is not named.** sight64 uses
  `AutoDeviceSelector`, so if the SDK exposes the Adventurer it will be
  picked up; if it doesn't, the Meta camera source reports "no eligible
  device". Check Meta's *Version Dependencies* page when the glasses arrive.
* Mock Device Kit has no Adventurer model; sight64 simulates with
  `GlassesModel.metaGlasses`.

## Camera

* `DeviceSession` (Bluetooth LE control) + `addCamera(config:)` +
  `camera.stream`; frames over Wi-Fi.
* sight64 requests `.raw` frames at 15 fps, resolution low/medium/high
  (360×640 / 504×896 / 720×1280 per Meta's docs). The SDK may lower
  resolution and frame rate under bandwidth pressure, so sight64 **measures**
  the delivered size and frame rate (Settings ▸ Meta Adventurer ▸ Stream).
* The glasses' recording resolution is not the stream resolution.

## Action Button — findings

| Question | Answer from SDK 1.1 docs | Verified on hardware |
|---|---|---|
| Do Action Button presses reach third-party apps? | Yes, via the **experimental** `MWDATInputs` module: `InputEvent.button(.action, source: .actionButton, timestampMs:)` | ✗ |
| Required session state | `session.addInputs(configuration:)` returns `nil` unless the `DeviceSession` is `.started` | ✗ |
| Single press | One generic button event per press (`ButtonType` has a single case `action`) | ✗ |
| Double press | **Not reported** for the Action Button | ✗ |
| Long press | **Not reported** for the Action Button | ✗ |
| Reserved by Meta | One-finger touchpad tap (pause/resume) and tap-and-hold (stop session) are reserved and never delivered. No Action Button reservation is documented. | ✗ |
| Do inputs interrupt the camera? | Not documented | ✗ |
| Configurable mappings | No SDK API to remap hardware buttons | — |
| Production availability | **Dev and beta release channels only**; the Inputs capability must be approved for the app in Wearables Developer Center; no runtime permission | — |
| Capture button | `InputEvent.capture` with `shortPress` / `hold` / `doublePress` | ✗ |

**What sight64 does:**

* Generic Action Button press → **Analyze current position** (configurable
  to any `AnalysisAction`).
* Double press → off by default. An *experimental* option derives a double
  press from two generic presses' SDK timestamps (≤ 400 ms). It must be
  validated on hardware before relying on it.
* Long press → not implemented (not reported by the SDK).
* Capture button → off by default (it may also trigger the glasses' own
  photo capture; unverified).
* The production app never depends on Inputs: on-screen buttons, keyboard
  shortcuts (A/R/M/P/S/K) and the in-app simulated Action Button all reach
  the same `AnalysisActionRouter`.

## Meta AI app setup

1. Install Meta AI and pair the glasses. Update Meta AI and the glasses
   firmware to the versions listed on Meta's Version Dependencies page for
   DAT 1.1.
2. Enable Developer Mode: Meta AI ▸ Settings ▸ App Info ▸ tap the version
   number 5 times ▸ Developer Mode.
3. Developer Mode lets an unregistered `MetaAppID` (empty / `0`) register.
   For release channels set `META_APP_ID` and `CLIENT_TOKEN` in
   `ios/project.yml` (from Wearables Developer Center) and your Apple Team ID.
4. To use the Action Button, enable the **Inputs** capability for the app in
   Wearables Developer Center, then turn on Settings ▸ Action Button ▸ "Use
   glasses inputs (experimental)" in sight64.

## Registration and permissions

* Settings ▸ Meta Adventurer ▸ Register with Meta AI →
  `Wearables.shared.startRegistration()`; Meta AI calls back via the
  `sight64://` URL scheme (`metaWearablesAction` query item) →
  `Wearables.shared.handleUrl(_:)`.
* Camera permission: `checkPermissionStatus(.camera)`, and only after the
  user starts a glasses session, `requestPermission(.camera)` (opens Meta AI).
* Info.plist / entitlements (already in the project): `MWDAT` dictionary,
  `NSBluetoothAlwaysUsageDescription`, `bluetooth-central` background mode,
  `NSLocalNetworkUsageDescription`, `_bonjour._tcp`, Hotspot Configuration
  and Wi-Fi Information entitlements. Analytics opt-out is set to **YES**.

## Session lifecycle handled

idle → starting → started → paused → stopped; pause/resume from the glasses
(touchpad tap) is reflected as "Paused"; doffing/folding/disconnect →
"Disconnected"; `StreamError.thermalHot`, `.batteryLow`, `.peakPowerLimit`
are surfaced as the stream error message. **When the app backgrounds,
sight64 stops the camera source and ends the glasses session** (as Meta's
CameraAccess sample does); restarting requires a user action.

## Audio routing

Speech uses `AVAudioSession` category `.playback`, mode `.voicePrompt`, with
`.duckOthers` and `.allowBluetoothA2DP`. If iOS routes audio to the glasses
as a Bluetooth output, speech plays there; sight64 shows the actual route
(Settings ▸ Audio ▸ Output, and the diagnostics panel). **Not verified.**

## Diagnostics

Developer mode shows per-frame stage timings (transfer, queue, convert,
detect, analyze, recognize), Stockfish time, speech start latency, stale
results dropped, and the audio route. Settings ▸ Diagnostics shows the
engine's UCI transcript.

## Mock Device Kit (no glasses)

DEBUG builds: choose **Simulated glasses** on Home. sight64 enables
`MockDeviceKit`, pairs `.metaGlasses`, powers on, unfolds and dons it, and
sets the mock camera feed to `sample-data/mock-board.mp4` if bundled
(HEVC/H.265 MP4 of a real board), otherwise the phone's back camera. Frames
flow through the real SDK stream path and the real vision pipeline. Settings
▸ Meta Adventurer lists controls for Action Button, capture press, touchpad
tap, don/doff, fold, battery 5%, thermal severe, firmware-update
requirement, camera-permission denial and power off.

## Known limitations

* Adventurer support in DAT 1.1 is unconfirmed.
* Action Button: generic press only; experimental; dev/beta channels only.
* The Meta-specific Swift files have **not been compiled** — this machine
  has no Xcode/iOS SDK. Expect small API-surface fixes on first build.
