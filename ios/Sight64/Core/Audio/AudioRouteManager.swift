@preconcurrency import AVFoundation
import Foundation
import Observation

/// Describes where speech will play. On Meta glasses, speech reaches the
/// open-ear speakers only if iOS routes audio to them as a Bluetooth output;
/// sight64 reports the route it observes and never claims glasses playback
/// that the system has not reported.
@MainActor
@Observable
public final class AudioRouteManager {
    public static let shared = AudioRouteManager()

    public struct Output: Sendable, Hashable, Identifiable {
        public var id: String { uid }
        public var uid: String
        public var name: String
        public var portType: String
        public var isBluetooth: Bool
    }

    public private(set) var outputs: [Output] = []
    public private(set) var lastChangeReason: String?
    public private(set) var interruptionActive = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        #if os(iOS)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                self?.lastChangeReason = reason.map(Self.describe)
                self?.refresh()
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated { self?.interruptionActive = type == .began }
        })
        #endif
        refresh()
    }

    /// Configures a spoken-audio session that ducks other audio and allows
    /// Bluetooth outputs (including glasses that present as Bluetooth audio).
    public func prepareForSpeech() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .voicePrompt,
                                    options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers, .allowBluetoothA2DP])
            try session.setActive(true, options: [])
        } catch {
            lastChangeReason = "Audio session error: \(error.localizedDescription)"
        }
        #endif
        refresh()
    }

    public func refresh() {
        #if os(iOS)
        outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map {
            Output(uid: $0.uid, name: $0.portName, portType: $0.portType.rawValue,
                   isBluetooth: [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType))
        }
        #else
        outputs = [Output(uid: "system", name: "System output", portType: "macOS", isBluetooth: false)]
        #endif
    }

    public var summary: String {
        guard let first = outputs.first else { return "No audio output" }
        return outputs.count == 1 ? first.name : outputs.map(\.name).joined(separator: " + ")
    }

    public var isBluetoothRoute: Bool { outputs.contains(where: \.isBluetooth) }

    #if os(iOS)
    private static func describe(_ r: AVAudioSession.RouteChangeReason) -> String {
        switch r {
        case .newDeviceAvailable: "New device connected"
        case .oldDeviceUnavailable: "Device disconnected"
        case .categoryChange: "Audio category changed"
        case .override: "Route overridden"
        case .wakeFromSleep: "Woke from sleep"
        case .noSuitableRouteForCategory: "No suitable route"
        case .routeConfigurationChange: "Route configuration changed"
        default: "Route changed"
        }
    }
    #endif
}
