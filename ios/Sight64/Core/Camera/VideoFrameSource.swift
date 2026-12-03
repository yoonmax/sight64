@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// Plays a recorded video through the pipeline in real time, with pause,
/// seek and single-frame stepping. Frames are delivered newest-only, so a
/// slow pipeline skips frames instead of falling behind the video clock.
public final class VideoFrameSource: CameraFrameSource, @unchecked Sendable {
    public let kind = CameraSourceKind.recordedVideo
    public let url: URL
    private let broadcaster = FrameStreamBroadcaster()
    private let lock = NSLock()
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var playTask: Task<Void, Never>?
    private var isPaused = false
    private var playbackRate = 1.0
    private var orientation: CGImagePropertyOrientation = .up
    public private(set) var duration: Double = 0
    public private(set) var frameRate: Double = 30
    public private(set) var naturalSize: CGSize = .zero
    /// Presentation time of the most recently delivered frame, in seconds.
    public private(set) var currentTime: Double = 0

    public var frames: AsyncStream<CameraFrame> { broadcaster.frames }
    public var states: AsyncStream<SourceConnectionState> { broadcaster.states }
    public var capabilities: SourceCapabilities {
        SourceCapabilities(isLive: false, supportsPause: true, supportsSeeking: true, supportsFrameStepping: true,
                           nominalFrameRate: frameRate, resolution: naturalSize)
    }

    public init(url: URL) { self.url = url }

    public func start() async throws {
        broadcaster.set(.connecting)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            broadcaster.set(.failed("no video track"))
            throw CocoaError(.fileReadCorruptFile)
        }
        let (rate, transform, size) = try await track.load(.nominalFrameRate, .preferredTransform, .naturalSize)
        duration = try await asset.load(.duration).seconds
        frameRate = Double(rate > 0 ? rate : 30)
        naturalSize = size
        orientation = Self.orientation(for: transform)
        try openReader(at: 0, asset: asset, track: track)
        broadcaster.set(.streaming)
        startLoop(asset: asset, track: track)
    }

    public func stop() async {
        playTask?.cancel()
        playTask = nil
        lock.withLock { reader?.cancelReading() }
        broadcaster.set(.idle)
        broadcaster.finish()
    }

    public func setPaused(_ paused: Bool) {
        lock.withLock { isPaused = paused }
        broadcaster.set(paused ? .paused : .streaming)
    }

    public var paused: Bool { lock.withLock { isPaused } }

    public func setRate(_ rate: Double) { lock.withLock { playbackRate = max(0.1, min(rate, 4)) } }

    /// Jumps to `seconds` and delivers the frame there.
    public func seek(to seconds: Double) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return }
        playTask?.cancel()
        try openReader(at: max(0, min(seconds, duration)), asset: asset, track: track)
        _ = deliverNextFrame()
        startLoop(asset: asset, track: track)
    }

    /// Delivers exactly one frame (use while paused).
    @discardableResult
    public func stepForward() -> Bool { deliverNextFrame() }

    // MARK: Internals

    private func openReader(at seconds: Double, asset: AVAsset, track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 600), duration: .positiveInfinity)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        lock.withLock {
            self.reader?.cancelReading()
            self.reader = reader
            self.output = output
        }
    }

    @discardableResult
    private func deliverNextFrame() -> Bool {
        guard let output = lock.withLock({ self.output }),
              let sample = output.copyNextSampleBuffer(),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return false }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        lock.withLock { currentTime = pts }
        broadcaster.send(CameraFrame(pixelBuffer: pixelBuffer, captureTime: pts, source: .recordedVideo,
                                     orientation: orientation, sequenceNumber: broadcaster.nextSequenceNumber()))
        return true
    }

    private func startLoop(asset: AVAsset, track: AVAssetTrack) {
        playTask = Task.detached(priority: .userInitiated) { [weak self] in
            var wallStart = ProcessInfo.processInfo.systemUptime
            var mediaStart = self?.currentTime ?? 0
            while !Task.isCancelled, let self {
                if self.paused {
                    try? await Task.sleep(for: .milliseconds(30))
                    wallStart = ProcessInfo.processInfo.systemUptime
                    mediaStart = self.currentTime
                    continue
                }
                guard self.deliverNextFrame() else {
                    self.broadcaster.set(.paused)
                    self.setPaused(true)
                    continue
                }
                let rate = self.lock.withLock { self.playbackRate }
                let due = wallStart + (self.currentTime - mediaStart) / rate
                let wait = due - ProcessInfo.processInfo.systemUptime
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
    }

    static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a, t.b, t.c, t.d) {
        case (0, 1, -1, 0): .right
        case (0, -1, 1, 0): .left
        case (-1, 0, 0, -1): .down
        default: .up
        }
    }
}
