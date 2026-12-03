import AVFoundation
import SwiftUI
import Sight64Core

public struct SettingsView: View {
    @Bindable var session: SessionController
    var glasses: GlassesIntegration?
    @State private var transcript: [String] = []
    @State private var datasetCount = 0

    public init(session: SessionController, glasses: GlassesIntegration?) {
        self.session = session
        self.glasses = glasses
    }

    private var advanced: Bool { session.settings.advancedMode }

    public var body: some View {
        Form {
            Section {
                Toggle("Advanced settings", isOn: $session.settings.advancedMode)
                if advanced { Toggle("Developer mode (timings, simulated input)", isOn: $session.settings.developerMode) }
            } footer: {
                Text("Beginner mode keeps the defaults. Advanced mode exposes engine, vision and input details.")
            }

            Section("Camera") {
                Picker("Resolution", selection: $session.settings.cameraResolution) {
                    ForEach(CameraResolution.allCases) { Text($0.title).tag($0) }
                }
                Picker("Default orientation", selection: $session.settings.defaultOrientation) {
                    ForEach(AppSettings.OrientationPreference.allCases) { Text($0.title).tag($0) }
                }
                Picker("I play", selection: $session.settings.playerColor) {
                    ForEach(PlayerColorPreference.allCases) { Text($0.title).tag($0) }
                }
            }

            adventurerSection
            actionButtonSection

            Section("Engine") {
                LabeledContent("Engine", value: session.coordinator.engineName ?? "Starting…")
                LabeledContent("Network", value: StockfishEngine.networkFileName)
                Picker("Default profile", selection: $session.settings.profile) {
                    ForEach(AnalysisProfile.allCases.filter { $0 != .review }) { Text($0.title).tag($0) }
                }
                if advanced {
                    Stepper("Threads: \(session.settings.engineThreads)", value: $session.settings.engineThreads,
                            in: 1...max(1, ProcessInfo.processInfo.activeProcessorCount))
                    Picker("Hash", selection: $session.settings.engineHashMB) {
                        ForEach([16, 32, 64, 128, 256], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                    ForEach(AnalysisProfile.allCases) { p in
                        Stepper("\(p.title): \(moveTime(p)) ms",
                                value: Binding(get: { moveTime(p) }, set: { session.settings.moveTimes[p.rawValue] = $0 }),
                                in: 100...30_000, step: 100)
                        Stepper("\(p.title) lines: \(multiPV(p))",
                                value: Binding(get: { multiPV(p) }, set: { session.settings.multiPV[p.rawValue] = $0 }), in: 1...8)
                    }
                }
            }

            Section("Audio") {
                Toggle("Speak recommendations", isOn: $session.settings.speech.autoSpeak)
                Toggle("Mute", isOn: $session.settings.speech.isMuted)
                Toggle("Include evaluation", isOn: $session.settings.speech.includeEvaluation)
                VStack(alignment: .leading) {
                    Text("Speech rate")
                    Slider(value: $session.settings.speech.rate, in: 0.2...0.9)
                }
                VStack(alignment: .leading) {
                    Text("Volume")
                    Slider(value: $session.settings.speech.volume, in: 0.2...1)
                }
                Picker("Voice", selection: $session.settings.speech.voiceIdentifier) {
                    Text("System default").tag(String?.none)
                    ForEach(SpeechManager.availableVoices, id: \.identifier) { v in
                        Text("\(v.name) (\(v.language))").tag(String?.some(v.identifier))
                    }
                }
                LabeledContent("Output", value: AudioRouteManager.shared.summary)
                Button("Test voice") { session.speech.say("Knight to f 3.") }
            }

            Section("Recognition") {
                ForEach(RecognitionModel.allCases) { m in
                    LabeledContent(m.displayName, value: session.installedModels.contains(m) ? "Installed" : "Not installed")
                }
                Picker("Model", selection: $session.settings.recognitionStrategy) {
                    ForEach(RecognitionStrategy.allCases) { Text($0.title).tag($0) }
                }
                if advanced {
                    Stepper("Confirmations per move: \(session.settings.confirmationsRequired)",
                            value: $session.settings.confirmationsRequired, in: 1...4)
                    VStack(alignment: .leading) {
                        Text("Square review threshold: \(Int(session.settings.reviewThreshold * 100))%")
                        Slider(value: $session.settings.reviewThreshold, in: 0.5...0.99)
                    }
                }
                Text("ChessQ models © the chessqueries authors, PolyForm Noncommercial 1.0.0. Personal, noncommercial use only; downloaded separately — see docs/MODEL_SETUP.md.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Allow saving example images", isOn: $session.settings.allowDataCollection)
                Toggle("Save sessions automatically", isOn: $session.settings.saveSessionsAutomatically)
                LabeledContent("Saved examples", value: "\(datasetCount)")
                Button("Delete saved examples", role: .destructive) {
                    Task { try? await DatasetCollector().deleteAll(); datasetCount = await DatasetCollector().count() }
                }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Frames are processed on this device and never uploaded. Video is never recorded. Example images are saved only when you tap Save example, and only with this setting on.")
            }

            if advanced {
                Section("Diagnostics") {
                    Button("Load engine transcript") { Task { transcript = await StockfishEngine.shared.diagnosticsTranscript() } }
                    ForEach(Array(transcript.suffix(30).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.caption2, design: .monospaced)).lineLimit(2)
                    }
                }
            }

            Section("About") {
                LabeledContent("Stockfish", value: "19 (GPL-3.0)")
                LabeledContent("Meta Wearables DAT", value: MetaSDKFindings.sdkVersion)
                Text("sight64 is for study, practice, post-game analysis and openly agreed engine-assisted games. It has no stealth or hidden modes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task { datasetCount = await DatasetCollector().count() }
    }

    private func moveTime(_ p: AnalysisProfile) -> Int { session.settings.moveTimes[p.rawValue] ?? p.defaultMoveTimeMilliseconds }
    private func multiPV(_ p: AnalysisProfile) -> Int { session.settings.multiPV[p.rawValue] ?? p.defaultMultiPV }

    @ViewBuilder
    private var adventurerSection: some View {
        Section {
            if let g = glasses, g.isSDKLinked {
                LabeledContent("Status", value: g.statusText)
                LabeledContent("Registration", value: g.registrationDescription)
                if let c = g.capabilities {
                    LabeledContent("Device", value: c.deviceName)
                    if let r = c.observedStreamResolution { LabeledContent("Stream (measured)", value: r) }
                    if let b = c.batteryLevel { LabeledContent("Battery", value: "\(b)%") }
                    if let t = c.thermalDescription { LabeledContent("Thermal", value: t) }
                    LabeledContent("Inputs", value: c.inputsCapability.label)
                }
                Button("Register with Meta AI") { Task { await g.register() } }
                Button("Unregister", role: .destructive) { Task { await g.unregister() } }
                Picker("Stream quality", selection: $session.settings.glassesStreamQuality) {
                    ForEach(AppSettings.GlassesStreamQuality.allCases) { Text($0.title).tag($0) }
                }
                if advanced || session.settings.developerMode {
                    ForEach(g.mockControls()) { control in
                        Button { Task { await control.run() } } label: { Label(control.title, systemImage: control.systemImage) }
                    }
                }
            } else {
                Text("Meta glasses are available in the iOS app, which links Meta's Wearables Device Access Toolkit.")
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("What the SDK supports (SDK \(MetaSDKFindings.sdkVersion))") {
                ForEach(MetaSDKFindings.all) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.title).font(.subheadline.weight(.semibold))
                        Text(f.detail).font(.caption).foregroundStyle(.secondary)
                        Text(f.verifiedOnHardware ? "Verified on hardware" : "Not yet verified on Adventurer hardware")
                            .font(.caption2.weight(.semibold)).foregroundStyle(f.verifiedOnHardware ? Theme.accent : Theme.warning)
                    }
                }
            }
        } header: {
            Text("Meta Adventurer")
        }
    }

    private var actionButtonSection: some View {
        Section {
            Toggle("Use glasses inputs (experimental)", isOn: $session.settings.enableExperimentalInputs)
            Picker("Action Button", selection: $session.settings.inputMapping.actionButton) {
                Text("Nothing").tag(AnalysisAction?.none)
                ForEach(AnalysisAction.allCases) { Text($0.title).tag(AnalysisAction?.some($0)) }
            }
            .disabled(!session.settings.enableExperimentalInputs)
            if advanced {
                Toggle("Detect double press from timing", isOn: $session.settings.inputMapping.deriveActionButtonDoublePress)
                Picker("Double press", selection: $session.settings.inputMapping.actionButtonDoublePress) {
                    Text("Nothing").tag(AnalysisAction?.none)
                    ForEach(AnalysisAction.allCases) { Text($0.title).tag(AnalysisAction?.some($0)) }
                }
                .disabled(!session.settings.inputMapping.deriveActionButtonDoublePress)
                Toggle("Use capture button", isOn: $session.settings.inputMapping.useCaptureButton)
            }
        } header: {
            Text("Action Button")
        } footer: {
            Text("Meta's SDK reports the Action Button as a single generic press through an experimental module that works only in development and beta builds. Long press isn't reported. On-screen buttons and keyboard shortcuts (A analyze, R repeat, M mute) always work.")
        }
    }
}
