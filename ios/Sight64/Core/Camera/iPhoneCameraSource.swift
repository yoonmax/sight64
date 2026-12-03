@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

public enum CameraResolution: String, Sendable, Codable, CaseIterable, Identifiable {
    case hd720, hd1080, uhd4K
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .hd720: "720p (battery saver)"
        case .hd1080: "1080p (recommended)"
        case .uhd4K: "4K (distant boards)"
        }
    }
    var preset: AVCaptureSession.Preset {
        switch self {
        case .hd720: .hd1280x720
        case .hd1080: .hd1920x1080
        case .uhd4K: .hd4K3840x2160
        }
    }
}

/// The phone's rear camera via AVFoundation. On macOS (developer harness)
/// it uses the default video device instead.
public final class IPhoneCameraSource: NSObject, CameraFrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let kind = CameraSourceKind.iPhoneCamera
    private let broadcaster = FrameStreamBroadcaster()
    private let session = AVCaptureSession()
    /// For preview layers. Do not reconfigure it from outside.
    public var captureSession: AVCaptureSession { session }
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "sight64.camera.frames", qos: .userInitiated)
    private let configQueue = DispatchQueue(label: "sight64.camera.config")
    private var device: AVCaptureDevice?
    private var observers: [NSObjectProtocol] = []
    public var resolution: CameraResolution
    #if os(iOS)
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    #endif

    public var frames: AsyncStream<CameraFrame> { broadcaster.frames }
    public var states: AsyncStream<SourceConnectionState> { broadcaster.states }
    public var capabilities: SourceCapabilities {
        let dims = device.map { CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription) }
        return SourceCapabilities(isLive: true, supportsPause: true, nominalFrameRate: 30,
                                  resolution: dims.map { CGSize(width: Int($0.width), height: Int($0.height)) })
    }

    public init(resolution: CameraResolution = .hd1080) {
        self.resolution = resolution
        super.init()
    }

    public static var authorizationStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    /// Requests camera permission through the standard iOS prompt.
    public static func requestAccess() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }

    public func start() async throws {
        broadcaster.set(.connecting)
        guard await Self.requestAccess() else {
            broadcaster.set(.failed("camera permission denied"))
            throw CocoaError(.userCancelled)
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            configQueue.async {
                do {
                    try self.configure()
                    self.session.startRunning()
                    self.broadcaster.set(.streaming)
                    c.resume()
                } catch {
                    self.broadcaster.set(.failed(error.localizedDescription))
                    c.resume(throwing: error)
                }
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            configQueue.async {
                self.session.stopRunning()
                c.resume()
            }
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        broadcaster.set(.idle)
        broadcaster.finish()
    }

    public func setPaused(_ paused: Bool) {
        configQueue.async {
            if paused { self.session.stopRunning() } else { self.session.startRunning() }
            self.broadcaster.set(paused ? .paused : .streaming)
        }
    }

    private func configure() throws {
        guard session.inputs.isEmpty else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        #if os(iOS)
        let found = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        #else
        let found = AVCaptureDevice.default(for: .video)
        #endif
        guard let device = found else { throw CocoaError(.featureUnsupported) }
        self.device = device
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
        session.addInput(input)
        if session.canSetSessionPreset(resolution.preset) { session.sessionPreset = resolution.preset }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        // Never queue frames: late frames are dropped by AVFoundation itself.
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CocoaError(.featureUnsupported) }
        session.addOutput(output)
        try device.lockForConfiguration()
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.unlockForConfiguration()
        #if os(iOS)
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotationCoordinator = coordinator
        if let connection = output.connection(with: .video),
           connection.isVideoRotationAngleSupported(coordinator.videoRotationAngleForHorizonLevelCapture) {
            connection.videoRotationAngle = coordinator.videoRotationAngleForHorizonLevelCapture
        }
        #endif
        observeInterruptions()
    }

    private func observeInterruptions() {
        let nc = NotificationCenter.default
        #if os(iOS)
        observers.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            let text: String
            switch reason {
            case .videoDeviceNotAvailableInBackground: text = "app in background"
            case .videoDeviceInUseByAnotherClient: text = "camera in use by another app"
            case .videoDeviceNotAvailableDueToSystemPressure: text = "device too hot"
            default: text = "camera unavailable"
            }
            self?.broadcaster.set(.interrupted(text))
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            self?.broadcaster.set(.streaming)
        })
        #endif
        observers.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            self?.broadcaster.set(.failed(err?.localizedDescription ?? "camera error"))
        })
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        broadcaster.send(CameraFrame(pixelBuffer: pb, captureTime: pts, source: .iPhoneCamera, orientation: .up,
                                     sequenceNumber: broadcaster.nextSequenceNumber()))
    }
}
