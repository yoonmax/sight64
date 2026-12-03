import Foundation

public enum AnalysisTrigger: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Analyze only when the user asks (button, Action Button, keyboard).
    case manual
    /// In an explicitly started practice session, analyze every newly confirmed position.
    case automaticPractice
    /// The user attempts a move first; the engine's move is revealed afterwards.
    case puzzle

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .manual: "On request"
        case .automaticPractice: "Practice"
        case .puzzle: "Puzzle"
        }
    }
}

public enum PlayerColorPreference: String, Sendable, Codable, CaseIterable, Identifiable {
    case white, black, both
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .white: "I play White"
        case .black: "I play Black"
        case .both: "Analyze both sides"
        }
    }
}

/// User preferences, persisted as JSON in UserDefaults.
public struct AppSettings: Sendable, Codable, Hashable {
    // Beginner / advanced
    public var advancedMode = false
    public var developerMode = false

    // Camera
    public var preferredSource: CameraSourceKind = .iPhoneCamera
    public var cameraResolution: CameraResolution = .hd1080
    public var defaultOrientation: OrientationPreference = .whiteAtBottom

    // Vision
    public var recognitionStrategy: RecognitionStrategy = .automatic
    public var confirmationsRequired = 2
    public var settleTime: Double = 0.45
    public var reviewThreshold = 0.85

    // Engine
    public var profile: AnalysisProfile = .balanced
    public var engineThreads = EngineConfiguration.recommendedThreads
    public var engineHashMB = 64
    public var moveTimes: [String: Int] = [:]
    public var multiPV: [String: Int] = [:]

    // Analysis
    public var trigger: AnalysisTrigger = .manual
    public var playerColor: PlayerColorPreference = .both

    // Audio
    public var speech = SpeechSettings()

    // Wearables
    public var inputMapping = InputMapping()
    /// Experimental MWDATInputs (dev/beta channels only).
    public var enableExperimentalInputs = false
    public var glassesStreamQuality: GlassesStreamQuality = .medium

    // Privacy
    public var allowDataCollection = false
    public var saveSessionsAutomatically = true

    public init() {}

    public enum OrientationPreference: String, Sendable, Codable, CaseIterable, Identifiable {
        case whiteAtBottom, blackAtBottom, ask
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .whiteAtBottom: "White at bottom"
            case .blackAtBottom: "Black at bottom"
            case .ask: "Always ask"
            }
        }
    }

    public enum GlassesStreamQuality: String, Sendable, Codable, CaseIterable, Identifiable {
        case low, medium, high
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
    }

    public var engineConfiguration: EngineConfiguration {
        EngineConfiguration(threads: engineThreads, hashMegabytes: engineHashMB)
    }

    public static let storageKey = "sight64.settings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: storageKey),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }
}
