import Foundation

/// Glasses input as sight64 understands it — a hardware-neutral mirror of
/// what Meta's (experimental) `MWDATInputs` module reports in SDK 1.1:
///
/// * `InputEvent.button(.action, source: .actionButton, ...)` — the Action
///   Button. SDK 1.1 reports a *generic press*: `ButtonType` has a single
///   case (`action`) and no single/double/long distinction.
/// * `InputEvent.capture(CapturePressType, ...)` — the capture button with
///   `shortPress`, `hold` and `doublePress`.
/// * `nav`, `select`, `back` — touchpad / Neural Band gestures. One-finger
///   tap and tap-and-hold are reserved by the glasses for session control.
public enum WearableInputEvent: Sendable, Equatable {
    case actionButton(timestampMs: Int64)
    case captureButton(CapturePress, timestampMs: Int64)
    case select(timestampMs: Int64)
    case back(timestampMs: Int64)
    case navigate(NavDirection, timestampMs: Int64)

    public enum CapturePress: String, Sendable, Codable, CaseIterable { case shortPress, hold, doublePress }
    public enum NavDirection: String, Sendable, Codable { case up, down, left, right }

    public var timestampMs: Int64 {
        switch self {
        case .actionButton(let t), .captureButton(_, let t), .select(let t), .back(let t), .navigate(_, let t): t
        }
    }
}

public enum InputAvailability: Sendable, Hashable {
    case available
    /// Not offered by this device / SDK, or the capability wasn't approved.
    case unavailable(String)
    /// Feature flag is off.
    case disabled

    public var label: String {
        switch self {
        case .available: "Available"
        case .unavailable(let why): "Unavailable — \(why)"
        case .disabled: "Off"
        }
    }
}

/// A source of wearable input events (real glasses, Mock Device Kit, or the
/// in-app simulator).
public protocol WearableInputAdapter: AnyObject, Sendable {
    var name: String { get }
    var events: AsyncStream<WearableInputEvent> { get }
    var availability: InputAvailability { get }
}

/// Injects events from the UI or tests. Used for the on-screen "simulate
/// Action Button" control and for automated tests without glasses.
public final class SimulatedInputAdapter: WearableInputAdapter, @unchecked Sendable {
    public let name = "Simulated input"
    public let events: AsyncStream<WearableInputEvent>
    private let continuation: AsyncStream<WearableInputEvent>.Continuation
    public var availability: InputAvailability { .available }

    public init() {
        (events, continuation) = AsyncStream.makeStream(of: WearableInputEvent.self, bufferingPolicy: .bufferingNewest(64))
    }

    public func inject(_ event: WearableInputEvent) { continuation.yield(event) }

    public func pressActionButton(at ms: Int64 = Int64(ProcessInfo.processInfo.systemUptime * 1000)) {
        inject(.actionButton(timestampMs: ms))
    }
}
