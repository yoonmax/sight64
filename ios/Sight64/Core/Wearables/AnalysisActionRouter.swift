import Foundation

/// What the user wants, independent of how they asked for it.
public enum AnalysisAction: String, Sendable, Codable, CaseIterable, Identifiable {
    case analyzeCurrentPosition
    case repeatRecommendation
    case startPracticeAnalysis
    case stopAnalysis
    case toggleAudio
    case confirmBoard
    case requestRecalibration

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .analyzeCurrentPosition: "Analyze position"
        case .repeatRecommendation: "Repeat recommendation"
        case .startPracticeAnalysis: "Start practice analysis"
        case .stopAnalysis: "Stop analysis"
        case .toggleAudio: "Mute / unmute"
        case .confirmBoard: "Confirm board"
        case .requestRecalibration: "Recalibrate board"
        }
    }
}

/// How glasses input maps to actions. Only mappings for events the SDK
/// actually delivers are offered in Settings.
public struct InputMapping: Sendable, Codable, Hashable {
    /// The Action Button's generic press (the only Action Button event SDK 1.1 reports).
    public var actionButton: AnalysisAction? = .analyzeCurrentPosition
    /// Experimental: derive a double press from two generic presses within
    /// `doublePressWindowMs`. Off by default — the SDK does not report double
    /// presses for the Action Button, and timing-derived gestures must be
    /// validated on hardware before they can be trusted.
    public var deriveActionButtonDoublePress = false
    public var actionButtonDoublePress: AnalysisAction? = .repeatRecommendation
    public var doublePressWindowMs: Int64 = 400
    /// Capture button press types (reported by SDK 1.1). Off by default
    /// because the capture button's system behaviour during a session must be
    /// verified on hardware first.
    public var useCaptureButton = false
    public var captureShortPress: AnalysisAction? = .analyzeCurrentPosition
    public var captureDoublePress: AnalysisAction? = .repeatRecommendation
    public var captureHold: AnalysisAction? = .stopAnalysis
    /// Touchpad double tap arrives as `select`.
    public var select: AnalysisAction? = .repeatRecommendation

    public init() {}
}

/// Routes every input — glasses events, on-screen buttons, keyboard
/// shortcuts, mock events — to `AnalysisAction`s.
public final class AnalysisActionRouter: @unchecked Sendable {
    public var mapping: InputMapping {
        get { lock.withLock { _mapping } }
        set { lock.withLock { _mapping = newValue } }
    }
    private var _mapping: InputMapping
    private let lock = NSLock()
    private let perform: @Sendable (AnalysisAction, String) -> Void
    private var pendingActionPress: Int64?
    private var pendingTask: Task<Void, Never>?
    private var listeners: [Task<Void, Never>] = []

    /// `perform(action, originDescription)` is called on an arbitrary thread.
    public init(mapping: InputMapping = InputMapping(), perform: @escaping @Sendable (AnalysisAction, String) -> Void) {
        _mapping = mapping
        self.perform = perform
    }

    deinit { listeners.forEach { $0.cancel() } }

    public func attach(_ adapter: any WearableInputAdapter) {
        let task = Task { [weak self] in
            for await event in adapter.events {
                self?.handle(event, from: adapter.name)
            }
        }
        lock.withLock { listeners.append(task) }
    }

    /// On-screen buttons and other direct UI triggers.
    public func trigger(_ action: AnalysisAction, origin: String = "screen") { perform(action, origin) }

    /// Keyboard shortcuts (simulator / iPad keyboard / Mac harness).
    public static let keyboardShortcuts: [Character: AnalysisAction] = [
        "a": .analyzeCurrentPosition, "r": .repeatRecommendation, "p": .startPracticeAnalysis,
        "s": .stopAnalysis, "m": .toggleAudio, "c": .confirmBoard, "k": .requestRecalibration,
    ]

    public func handleKey(_ key: Character) {
        if let action = Self.keyboardShortcuts[Character(key.lowercased())] { perform(action, "keyboard") }
    }

    public func handle(_ event: WearableInputEvent, from origin: String) {
        let m = mapping
        switch event {
        case .actionButton(let t):
            guard m.deriveActionButtonDoublePress else {
                if let a = m.actionButton { perform(a, "\(origin) · Action Button") }
                return
            }
            lock.lock()
            if let first = pendingActionPress, t - first <= m.doublePressWindowMs {
                pendingActionPress = nil
                pendingTask?.cancel()
                lock.unlock()
                if let a = m.actionButtonDoublePress { perform(a, "\(origin) · Action Button ×2") }
            } else {
                pendingActionPress = t
                pendingTask?.cancel()
                pendingTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(m.doublePressWindowMs)))
                    guard !Task.isCancelled, let self else { return }
                    let fire = self.lock.withLock { () -> Bool in
                        guard self.pendingActionPress == t else { return false }
                        self.pendingActionPress = nil
                        return true
                    }
                    if fire, let a = m.actionButton { self.perform(a, "\(origin) · Action Button") }
                }
                lock.unlock()
            }
        case .captureButton(let press, _):
            guard m.useCaptureButton else { return }
            let action: AnalysisAction? = switch press {
            case .shortPress: m.captureShortPress
            case .doublePress: m.captureDoublePress
            case .hold: m.captureHold
            }
            if let action { perform(action, "\(origin) · capture \(press.rawValue)") }
        case .select:
            if let a = m.select { perform(a, "\(origin) · select") }
        case .back, .navigate:
            break
        }
    }
}
