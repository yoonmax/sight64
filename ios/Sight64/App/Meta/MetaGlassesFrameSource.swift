#if canImport(MWDATCore) && canImport(MWDATCamera)
import CoreMedia
import Foundation
import MWDATCamera
import MWDATCore
import Sight64Core
import UIKit

/// Camera frames from Meta glasses through the official Wearables Device
/// Access Toolkit (SDK 1.1). Lifecycle follows Meta's CameraAccess sample:
/// create + start a DeviceSession, wait for `.started`, check/request the
/// camera permission, `addCamera(config:)`, subscribe, then `stream.start()`.
/// Frames arrive as raw (decoded) video and enter the same pipeline as every
/// other source.
final class MetaGlassesFrameSource: CameraFrameSource, @unchecked Sendable {
    let kind: CameraSourceKind
    private let broadcaster = FrameStreamBroadcaster()
    private let manager: MetaSessionManager
    private let configuration: StreamConfiguration
    private let tokens = ListenerTokenBag()
    private var camera: Camera?
    private let lock = NSLock()
    private var frameCount = 0
    private var firstFrameTime: TimeInterval?
    private(set) var observedSize: CGSize?

    var frames: AsyncStream<CameraFrame> { broadcaster.frames }
    var states: AsyncStream<SourceConnectionState> { broadcaster.states }
    var capabilities: SourceCapabilities {
        SourceCapabilities(isLive: true, supportsPause: true, nominalFrameRate: Double(configuration.frameRate),
                           resolution: observedSize)
    }

    init(manager: MetaSessionManager, simulated: Bool, quality: AppSettings.GlassesStreamQuality) {
        self.manager = manager
        kind = simulated ? .mockMetaGlasses : .metaGlasses
        let resolution: StreamingResolution = switch quality {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
        // Raw frames avoid an extra HEVC decode; 15 fps is plenty for board tracking.
        configuration = StreamConfiguration(videoCodec: .raw, resolution: resolution, frameRate: 15)
    }

    func start() async throws {
        broadcaster.set(.connecting)
        do {
            let session = try await manager.startedSession()
            if try await Wearables.shared.checkPermissionStatus(.camera) != .granted {
                guard try await Wearables.shared.requestPermission(.camera) == .granted else {
                    broadcaster.set(.failed("camera permission not granted in Meta AI"))
                    return
                }
            }
            guard let camera = try session.addCamera(config: configuration) else {
                broadcaster.set(.failed("the glasses session is not started"))
                return
            }
            self.camera = camera
            let stream = camera.stream
            stream.statePublisher.listen { [weak self] state in
                self?.handle(state)
            }.store(in: tokens)
            stream.errorPublisher.listen { [weak self] error in
                self?.broadcaster.set(.failed(error.localizedDescription))
            }.store(in: tokens)
            stream.videoFramePublisher.listen { [weak self] frame in
                self?.deliver(frame)
            }.store(in: tokens)
            stream.start()
        } catch {
            broadcaster.set(.failed(error.localizedDescription))
            throw error
        }
    }

    func stop() async {
        camera?.stop()
        camera = nil
        broadcaster.set(.idle)
        broadcaster.finish()
    }

    private func handle(_ state: StreamState) {
        switch state {
        case .streaming: broadcaster.set(.streaming)
        case .paused: broadcaster.set(.paused)
        case .waitingForDevice: broadcaster.set(.interrupted("waiting for glasses"))
        case .starting: broadcaster.set(.connecting)
        case .stopped: broadcaster.set(.disconnected("stream stopped"))
        default: break
        }
    }

    private func deliver(_ frame: VideoFrame) {
        let now = ProcessInfo.processInfo.systemUptime
        let sequence = broadcaster.nextSequenceNumber()
        if let pixelBuffer = CMSampleBufferGetImageBuffer(frame.sampleBuffer) {
            let pts = CMSampleBufferGetPresentationTimeStamp(frame.sampleBuffer).seconds
            record(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer), now: now)
            broadcaster.send(CameraFrame(pixelBuffer: pixelBuffer, captureTime: pts.isFinite ? pts : now, arrivalTime: now,
                                         source: kind, sequenceNumber: sequence))
        } else if let image = frame.makeUIImage()?.cgImage {
            record(width: image.width, height: image.height, now: now)
            broadcaster.send(CameraFrame(image: image, captureTime: now, arrivalTime: now, source: kind, sequenceNumber: sequence))
        }
    }

    private func record(width: Int, height: Int, now: TimeInterval) {
        lock.withLock {
            observedSize = CGSize(width: width, height: height)
            frameCount += 1
            if firstFrameTime == nil { firstFrameTime = now }
        }
        manager.recordStream(width: width, height: height, fps: measuredFrameRate(now: now))
    }

    private func measuredFrameRate(now: TimeInterval) -> Double? {
        lock.withLock {
            guard let first = firstFrameTime, now - first > 1 else { return nil }
            return Double(frameCount) / (now - first)
        }
    }
}
#endif
