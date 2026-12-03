import Foundation

/// What a connected wearable can do for sight64, as established from the
/// SDK at runtime — never assumed from marketing specifications.
public struct WearableCapabilities: Sendable, Hashable {
    public var deviceName: String
    public var modelIdentifier: String
    public var cameraStreaming: Bool
    /// Width × height of the stream the SDK actually delivers (measured from frames).
    public var observedStreamResolution: String?
    public var observedFrameRate: Double?
    public var inputsCapability: InputAvailability
    public var batteryLevel: Int?
    public var thermalDescription: String?
    public var isWorn: Bool?

    public init(deviceName: String, modelIdentifier: String, cameraStreaming: Bool,
                observedStreamResolution: String? = nil, observedFrameRate: Double? = nil,
                inputsCapability: InputAvailability, batteryLevel: Int? = nil,
                thermalDescription: String? = nil, isWorn: Bool? = nil) {
        self.deviceName = deviceName
        self.modelIdentifier = modelIdentifier
        self.cameraStreaming = cameraStreaming
        self.observedStreamResolution = observedStreamResolution
        self.observedFrameRate = observedFrameRate
        self.inputsCapability = inputsCapability
        self.batteryLevel = batteryLevel
        self.thermalDescription = thermalDescription
        self.isWorn = isWorn
    }
}

/// Findings about Meta's Wearables Device Access Toolkit relevant to the
/// Meta Adventurer, verified against the SDK 1.1 documentation on 2026-12-02.
/// Shown in Settings ▸ Adventurer connection so the user can see what is
/// and isn't confirmed.
public enum MetaSDKFindings {
    public static let sdkVersion = "1.1.0"

    public struct Finding: Sendable, Identifiable {
        public var id: String { title }
        public var title: String
        public var detail: String
        public var verifiedOnHardware: Bool
    }

    public static let all: [Finding] = [
        Finding(title: "Adventurer support",
                detail: "SDK 1.1 documentation lists Ray-Ban Meta (Gen 1/2), Ray-Ban Meta Optics, Meta glasses, Meta Ray-Ban Display, Oakley Meta HSTN and Oakley Meta Vanguard. The Adventurer is not named; sight64 uses AutoDeviceSelector and reports whatever device the SDK selects.",
                verifiedOnHardware: false),
        Finding(title: "Action Button events",
                detail: "Exposed only through the experimental MWDATInputs module as InputEvent.button(.action, source: .actionButton). ButtonType has a single case; no single/double/long press distinction is reported.",
                verifiedOnHardware: false),
        Finding(title: "Release channel restriction",
                detail: "Inputs are 'dev and beta only': usable in development and beta release channels, not in production releases. The capability must also be approved for the app in Wearables Developer Center; there is no runtime permission to request.",
                verifiedOnHardware: false),
        Finding(title: "Session requirement",
                detail: "session.addInputs(configuration:) returns nil unless the DeviceSession is already .started. Adding the capability starts it.",
                verifiedOnHardware: false),
        Finding(title: "Reserved interactions",
                detail: "During a session (without display content) a one-finger touchpad tap pauses/resumes the session and tap-and-hold stops it. Apps never receive these.",
                verifiedOnHardware: false),
        Finding(title: "Capture button",
                detail: "Reported as InputEvent.capture with shortPress, hold and doublePress. Whether the glasses also take a photo during a session is unverified, so sight64 leaves capture-button mapping off by default.",
                verifiedOnHardware: false),
        Finding(title: "Camera stream",
                detail: "Camera streaming runs over Wi-Fi (Bluetooth LE for control). Resolution presets are low/medium/high; the actual delivered size is measured from frames, not assumed from the glasses' recording specs.",
                verifiedOnHardware: false),
        Finding(title: "Background behaviour",
                detail: "Meta's CameraAccess sample ends the preview session when the app backgrounds. sight64 does the same and requires a user action to restart.",
                verifiedOnHardware: false),
        Finding(title: "Speech through glasses",
                detail: "sight64 uses the standard iOS audio route. Whether speech plays on the glasses' open-ear speakers during an active session depends on iOS routing the glasses as a Bluetooth output — unverified until tested.",
                verifiedOnHardware: false),
    ]
}
