import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

public enum CameraSourceKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case iPhoneCamera
    case photo
    case recordedVideo
    case metaGlasses
    case mockMetaGlasses

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iPhoneCamera: "iPhone camera"
        case .photo: "Photo"
        case .recordedVideo: "Recorded video"
        case .metaGlasses: "Meta glasses"
        case .mockMetaGlasses: "Simulated glasses"
        }
    }

    public var systemImage: String {
        switch self {
        case .iPhoneCamera: "camera"
        case .photo: "photo"
        case .recordedVideo: "film"
        case .metaGlasses: "eyeglasses"
        case .mockMetaGlasses: "eyeglasses.slash"
        }
    }
}

/// One frame from any source. Exactly one of `pixelBuffer` / `image` is set.
public struct CameraFrame: @unchecked Sendable {
    public var pixelBuffer: CVPixelBuffer?
    public var image: CGImage?
    /// Capture time on the source's clock (seconds, monotonic where available).
    public var captureTime: TimeInterval
    /// When the frame reached the app (`ProcessInfo.systemUptime`).
    public var arrivalTime: TimeInterval
    public var source: CameraSourceKind
    /// Rotation needed to display the frame upright. Sources apply it where
    /// they can; `.up` means pixels are already upright.
    public var orientation: CGImagePropertyOrientation
    public var sequenceNumber: Int

    public init(pixelBuffer: CVPixelBuffer? = nil, image: CGImage? = nil, captureTime: TimeInterval,
                arrivalTime: TimeInterval = ProcessInfo.processInfo.systemUptime, source: CameraSourceKind,
                orientation: CGImagePropertyOrientation = .up, sequenceNumber: Int) {
        self.pixelBuffer = pixelBuffer
        self.image = image
        self.captureTime = captureTime
        self.arrivalTime = arrivalTime
        self.source = source
        self.orientation = orientation
        self.sequenceNumber = sequenceNumber
    }

    public var size: CGSize {
        if let pb = pixelBuffer { return CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)) }
        if let img = image { return CGSize(width: img.width, height: img.height) }
        return .zero
    }

    /// Upright CGImage of the frame (converted lazily for pixel-buffer sources).
    public func makeCGImage(maxDimension: Int? = nil) -> CGImage? {
        if let image, maxDimension == nil || max(image.width, image.height) <= maxDimension! { return image }
        let ci: CIImageLike
        if let pb = pixelBuffer { ci = .pixelBuffer(pb) } else if let image { ci = .cg(image) } else { return nil }
        return ci.render(orientation: orientation, maxDimension: maxDimension)
    }
}

/// Small helper so Core Image stays an implementation detail.
enum CIImageLike {
    case pixelBuffer(CVPixelBuffer)
    case cg(CGImage)
}

public enum SourceConnectionState: Sendable, Equatable {
    case idle
    case connecting
    case streaming
    case paused
    /// Temporarily unavailable (phone call, another app took the camera,
    /// glasses removed). The source resumes on its own when possible.
    case interrupted(String)
    case disconnected(String)
    case failed(String)

    public var label: String {
        switch self {
        case .idle: "Not started"
        case .connecting: "Connecting"
        case .streaming: "Live"
        case .paused: "Paused"
        case .interrupted(let why): "Interrupted — \(why)"
        case .disconnected(let why): "Disconnected — \(why)"
        case .failed(let why): "Unavailable — \(why)"
        }
    }

    public var isActive: Bool { self == .streaming }
}

public struct SourceCapabilities: Sendable, Hashable {
    public var isLive: Bool
    public var supportsPause: Bool
    public var supportsSeeking: Bool
    public var supportsFrameStepping: Bool
    public var nominalFrameRate: Double?
    public var resolution: CGSize?

    public init(isLive: Bool, supportsPause: Bool = false, supportsSeeking: Bool = false,
                supportsFrameStepping: Bool = false, nominalFrameRate: Double? = nil, resolution: CGSize? = nil) {
        self.isLive = isLive
        self.supportsPause = supportsPause
        self.supportsSeeking = supportsSeeking
        self.supportsFrameStepping = supportsFrameStepping
        self.nominalFrameRate = nominalFrameRate
        self.resolution = resolution
    }
}

/// Every camera — iPhone, imported photo, recorded video, Meta glasses or
/// simulated glasses — feeds the same `FrameProcessingPipeline` through this
/// protocol. Sources drop stale frames themselves: `frames` keeps only the
/// newest frame when the consumer is busy, so latency never accumulates.
public protocol CameraFrameSource: AnyObject, Sendable {
    var kind: CameraSourceKind { get }
    var capabilities: SourceCapabilities { get }
    /// Frames, newest-only buffering. A source has a single consumer.
    var frames: AsyncStream<CameraFrame> { get }
    /// Connection state changes, starting with the current state.
    var states: AsyncStream<SourceConnectionState> { get }
    func start() async throws
    func stop() async
}

/// Helper that owns a newest-only frame stream plus a state stream.
public final class FrameStreamBroadcaster: @unchecked Sendable {
    public let frames: AsyncStream<CameraFrame>
    public let states: AsyncStream<SourceConnectionState>
    private let frameContinuation: AsyncStream<CameraFrame>.Continuation
    private let stateContinuation: AsyncStream<SourceConnectionState>.Continuation
    private let lock = NSLock()
    private var sequence = 0
    public private(set) var state: SourceConnectionState = .idle

    public init() {
        (frames, frameContinuation) = AsyncStream.makeStream(of: CameraFrame.self, bufferingPolicy: .bufferingNewest(1))
        (states, stateContinuation) = AsyncStream.makeStream(of: SourceConnectionState.self, bufferingPolicy: .bufferingNewest(8))
        stateContinuation.yield(.idle)
    }

    public func nextSequenceNumber() -> Int { lock.withLock { sequence += 1; return sequence } }

    public func send(_ frame: CameraFrame) { frameContinuation.yield(frame) }

    public func set(_ newState: SourceConnectionState) {
        let changed = lock.withLock { () -> Bool in
            guard state != newState else { return false }
            state = newState
            return true
        }
        if changed { stateContinuation.yield(newState) }
    }

    public func finish() {
        frameContinuation.finish()
        stateContinuation.finish()
    }
}
