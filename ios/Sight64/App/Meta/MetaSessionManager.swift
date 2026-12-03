#if canImport(MWDATCore)
import Foundation
import MWDATCore
import Observation
import Sight64Core
import Sight64UI
#if canImport(MWDATInputs)
import MWDATInputs
#endif
#if DEBUG && canImport(MWDATMockDevice)
import MWDATMockDevice
#endif

enum MetaIntegrationError: LocalizedError {
    case noDevice
    case sessionNotStarted(String)
    case notRegistered

    var errorDescription: String? {
        switch self {
        case .noDevice: "No glasses available. Open Meta AI, connect your glasses and enable Developer Mode."
        case .sessionNotStarted(let s): "The glasses session didn't start (\(s))."
        case .notRegistered: "Register sight64 with Meta AI first (Settings ▸ Meta Adventurer)."
        }
    }
}

/// Owns registration, the DeviceSession and (optionally) experimental inputs.
/// One session at a time; it is stopped when the app backgrounds, matching
/// Meta's CameraAccess sample — streaming does not continue in the background.
@MainActor
@Observable
final class MetaSessionManager: GlassesIntegration {
    private(set) var registrationState = "Unknown"
    private(set) var sessionStateText = "No session"
    private(set) var capabilities: WearableCapabilities?
    private(set) var inputsAvailability: InputAvailability = .disabled
    var enableExperimentalInputs = false
    var streamQuality: AppSettings.GlassesStreamQuality = .medium

    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private let sessionTokens = ListenerTokenBag()
    @ObservationIgnored private var inputsTask: Task<Void, Never>?
    @ObservationIgnored private let glassesInput = MetaInputAdapter()
    @ObservationIgnored private var simulatedMode = false
    #if DEBUG && canImport(MWDATMockDevice)
    @ObservationIgnored private var mockGlasses: MockGlasses?
    #endif

    var isSDKLinked: Bool { true }
    var statusText: String { sessionStateText }
    var registrationDescription: String { registrationState }
    var inputAdapter: (any WearableInputAdapter)? { glassesInput }

    init() {
        Task { [weak self] in
            for await state in Wearables.shared.registrationStateStream() {
                self?.registrationState = String(describing: state)
            }
        }
    }

    func handle(url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        _ = try? await Wearables.shared.handleUrl(url)
    }

    func register() async {
        do { try await Wearables.shared.startRegistration() } catch { registrationState = error.localizedDescription }
    }

    func unregister() async {
        do { try await Wearables.shared.startUnregistration() } catch { registrationState = error.localizedDescription }
    }

    func makeSource(simulated: Bool) async throws -> any CameraFrameSource {
        if simulated { try prepareMockDevice() }
        simulatedMode = simulated
        return MetaGlassesFrameSource(manager: self, simulated: simulated, quality: streamQuality)
    }

    /// Creates (or reuses) a DeviceSession and waits until it is `.started`.
    nonisolated func startedSession() async throws -> DeviceSession {
        try await MainActor.run { try self.ensureSession() }
        let session = await MainActor.run { self.session! }
        if session.state == .started { return session }
        for await state in session.stateStream() {
            if state == .started { break }
            if state == .stopped { throw MetaIntegrationError.sessionNotStarted("stopped") }
        }
        await MainActor.run { self.attachInputsIfEnabled(to: session) }
        return session
    }

    private func ensureSession() throws {
        if let session, session.state != .stopped { return }
        let selector = AutoDeviceSelector(wearables: Wearables.shared)
        let session = try Wearables.shared.createSession(deviceSelector: selector)
        self.session = session
        session.statePublisher.listen { [weak self] state in
            Task { @MainActor in self?.sessionStateChanged(state) }
        }.store(in: sessionTokens)
        session.errorPublisher.listen { [weak self] error in
            Task { @MainActor in self?.sessionStateText = error.localizedDescription }
        }.store(in: sessionTokens)
        try session.start()
    }

    private func sessionStateChanged(_ state: DeviceSessionState) {
        sessionStateText = String(describing: state)
        if state == .stopped {
            inputsTask?.cancel()
            inputsTask = nil
            session = nil
        }
        refreshDeviceState()
    }

    private func refreshDeviceState() {
        guard let device = session?.device else { return }
        var caps = capabilities ?? WearableCapabilities(deviceName: device.name, modelIdentifier: String(describing: device.deviceType),
                                                        cameraStreaming: true, inputsCapability: inputsAvailability)
        caps.deviceName = device.name
        caps.batteryLevel = device.batteryLevel
        caps.thermalDescription = String(describing: device.thermalLevel)
        caps.inputsCapability = inputsAvailability
        capabilities = caps
    }

    nonisolated func recordStream(width: Int, height: Int, fps: Double?) {
        Task { @MainActor in
            guard var caps = self.capabilities else { return }
            caps.observedStreamResolution = "\(width)×\(height)"
            if let fps { caps.observedFrameRate = fps }
            self.capabilities = caps
        }
    }

    /// Stops everything. Called when the app moves to the background.
    func endSession() {
        inputsTask?.cancel()
        inputsTask = nil
        session?.stop()
    }

    // MARK: Experimental inputs (Action Button)

    private func attachInputsIfEnabled(to session: DeviceSession) {
        #if canImport(MWDATInputs)
        guard enableExperimentalInputs else {
            inputsAvailability = .disabled
            return
        }
        do {
            // Returns nil unless the session is .started. Adding starts the capability.
            guard let inputs = try session.addInputs(configuration: InputsConfiguration(consumeBack: false)) else {
                inputsAvailability = .unavailable("session not started")
                return
            }
            inputsAvailability = .available
            let events = inputs.events
            let adapter = glassesInput
            inputsTask = Task.detached {
                for await event in events {
                    switch event {
                    case .button(_, let source, let ts):
                        // ButtonType has a single case (.action) in SDK 1.1.
                        if case .actionButton = source { adapter.send(.actionButton(timestampMs: ts)) }
                    case .capture(let press, _, let ts):
                        let mapped: WearableInputEvent.CapturePress = switch press {
                        case .shortPress: .shortPress
                        case .hold: .hold
                        case .doublePress: .doublePress
                        @unknown default: .shortPress
                        }
                        adapter.send(.captureButton(mapped, timestampMs: ts))
                    case .select(_, let ts): adapter.send(.select(timestampMs: ts))
                    case .back(_, let ts): adapter.send(.back(timestampMs: ts))
                    case .nav, .drag: break
                    @unknown default: break
                    }
                }
            }
        } catch {
            // InputsError.permissionDenied means the capability isn't approved
            // for this app in Wearables Developer Center.
            inputsAvailability = .unavailable(error.localizedDescription)
        }
        refreshDeviceState()
        #else
        inputsAvailability = .unavailable("MWDATInputs not linked")
        #endif
    }

    // MARK: Mock Device Kit

    private func prepareMockDevice() throws {
        #if DEBUG && canImport(MWDATMockDevice)
        let kit = MockDeviceKit.shared
        kit.enable()
        if mockGlasses == nil {
            let glasses = try kit.pairGlasses(model: .metaGlasses)
            glasses.powerOn()
            glasses.unfold()
            glasses.don()
            if let feed = Bundle.main.url(forResource: "mock-board", withExtension: "mp4") {
                // Real chessboard footage — frames go through the real vision pipeline.
                glasses.services.camera.setCameraFeed(fileURL: feed)
            } else {
                glasses.services.camera.setCameraFeed(cameraFacing: .back)
            }
            mockGlasses = glasses
        }
        #else
        throw MetaIntegrationError.noDevice
        #endif
    }

    func mockControls() -> [MockControl] {
        #if DEBUG && canImport(MWDATMockDevice)
        guard let g = mockGlasses else {
            return [MockControl("Pair simulated glasses", systemImage: "link") { try? self.prepareMockDevice() }]
        }
        return [
            MockControl("Action Button", systemImage: "button.programmable") { g.services.input.button(type: .action) },
            MockControl("Capture press", systemImage: "camera") { g.services.input.capture(pressType: .shortPress) },
            MockControl("Touchpad tap (pause/resume)", systemImage: "hand.tap") { g.services.captouch.tap() },
            MockControl("Take glasses off", systemImage: "eyeglasses") { g.doff() },
            MockControl("Put glasses on", systemImage: "eyeglasses") { g.don() },
            MockControl("Fold (disconnect)", systemImage: "rectangle.compress.vertical") { g.fold() },
            MockControl("Unfold", systemImage: "rectangle.expand.vertical") { g.unfold() },
            MockControl("Battery 5%", systemImage: "battery.0percent") { g.setBatteryLevel(5) },
            MockControl("Battery 80%", systemImage: "battery.75percent") { g.setBatteryLevel(80) },
            MockControl("Thermal: severe", systemImage: "thermometer.high") { g.setThermalLevel(.severe) },
            MockControl("Require firmware update", systemImage: "arrow.down.circle") {
                g.services.setFirmwareUpdateRequirementEnabled(true)
            },
            MockControl("Deny camera permission", systemImage: "hand.raised") {
                MockDeviceKit.shared.permissions.set(.camera, .denied)
            },
            MockControl("Power off", systemImage: "power") { g.powerOff() },
        ]
        #else
        return []
        #endif
    }
}

/// Bridges MWDATInputs events into sight64's hardware-neutral input stream.
final class MetaInputAdapter: WearableInputAdapter, @unchecked Sendable {
    let name = "Meta glasses"
    let events: AsyncStream<WearableInputEvent>
    private let continuation: AsyncStream<WearableInputEvent>.Continuation
    var availability: InputAvailability { .available }

    init() {
        (events, continuation) = AsyncStream.makeStream(of: WearableInputEvent.self, bufferingPolicy: .bufferingNewest(64))
    }

    func send(_ event: WearableInputEvent) { continuation.yield(event) }
}
#endif
