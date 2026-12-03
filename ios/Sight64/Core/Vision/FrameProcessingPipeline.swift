import CoreGraphics
import Foundation

public enum RecognitionStrategy: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Lite (full frame, orientation-aware) to establish a position; Nano on
    /// the board crop while tracking.
    case automatic
    case nano
    case lite

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .nano: "ChessQ Nano (fastest)"
        case .lite: "ChessQ Lite (most accurate)"
        }
    }
}

/// Timestamped stage durations for one frame, in milliseconds.
public struct StageTimings: Sendable, Codable, Hashable {
    /// Capture → arrival in the app (only when both clocks are comparable).
    public var transfer: Double?
    /// Arrival → processing start (time spent waiting behind a busy pipeline).
    public var queue: Double = 0
    public var conversion: Double = 0
    public var detection: Double = 0
    public var analysis: Double = 0
    public var recognition: Double?
    public var total: Double = 0
}

public struct PipelineSnapshot: Sendable {
    public var sequenceNumber: Int
    public var source: CameraSourceKind
    public var frameSize: CGSize
    /// Downscaled frame used for processing (for display by non-preview sources).
    public var frameImage: CGImage?
    public var detection: BoardDetection?
    public var corners: BoardCorners?
    public var cornersAreManual: Bool
    public var trackingState: TrackingState
    public var observation: BoardObservation?
    public var confidence: ConfidenceReport?
    public var orientation: OrientationEstimator.Estimate?
    public var sceneMotion: Double
    public var changedCells: Int
    public var timings: StageTimings
    public var effects: [TrackerEffect]
}

public struct PipelineConfiguration: Sendable {
    public var processingDimension = 1280
    public var strategy: RecognitionStrategy = .automatic
    /// Run full board detection at most this often while the board is steady.
    public var fullDetectionInterval: TimeInterval = 0.6
    public var tracker = TemporalTracker.Configuration()
    public init() {}
}

/// The single vision pipeline every camera source feeds. Stages:
/// acquisition → conversion → board localisation → rectified per-square
/// analysis → temporal tracking → (only when needed) piece recognition →
/// legal-transition matching.
public actor FrameProcessingPipeline {
    public nonisolated let snapshots: AsyncStream<PipelineSnapshot>
    private let continuation: AsyncStream<PipelineSnapshot>.Continuation

    public private(set) var configuration: PipelineConfiguration
    private var detector = BoardDetector()
    private let analyzer = OccupancyAnalyzer()
    private let orientationEstimator = OrientationEstimator()
    private var tracker: TemporalTracker
    private var nano: ChessQRecognizer?
    private var lite: ChessQRecognizer?
    private var recognizersLoaded = false

    private var corners: BoardCorners?
    private var manualCorners: BoardCorners?
    private var lastDetection: BoardDetection?
    private var lastFullDetection: TimeInterval = 0
    private var previousSignature: OccupancyAnalyzer.Signature?
    private var referenceSignature: OccupancyAnalyzer.Signature?
    private var lastSceneMotion = 0.0
    private var recognitionDue = false
    private var latestImage: RGBAImage?
    private var latestCGImage: CGImage?
    private var latestObservation: BoardObservation?
    public private(set) var confirmedOrientation: BoardOrientation?
    private var lastOrientationEstimate: OrientationEstimator.Estimate?

    public init(configuration: PipelineConfiguration = PipelineConfiguration()) {
        self.configuration = configuration
        tracker = TemporalTracker(configuration: configuration.tracker)
        (snapshots, continuation) = AsyncStream.makeStream(of: PipelineSnapshot.self, bufferingPolicy: .bufferingNewest(2))
    }

    // MARK: Configuration & control

    public func setStrategy(_ strategy: RecognitionStrategy) { configuration.strategy = strategy }

    public func loadRecognizers() {
        guard !recognizersLoaded else { return }
        recognizersLoaded = true
        nano = try? ChessQRecognizer(model: .chessqNano)
        lite = try? ChessQRecognizer(model: .chessqLite)
    }

    public var installedModels: [RecognitionModel] {
        [nano.map { _ in RecognitionModel.chessqNano }, lite.map { _ in RecognitionModel.chessqLite }].compactMap { $0 }
    }

    /// Locks the board corners (user dragged them). `nil` returns to automatic detection.
    public func setManualCorners(_ corners: BoardCorners?) {
        manualCorners = corners
        if let corners { self.corners = corners }
        previousSignature = nil
        referenceSignature = nil
    }

    /// The user (or a confident photo recognition) verified a position.
    public func confirm(position: ChessPosition, orientation: BoardOrientation) {
        confirmedOrientation = orientation
        let effects = tracker.confirm(position)
        if effects.contains(where: { if case .captureReference = $0 { true } else { false } }) {
            referenceSignature = previousSignature
        }
    }

    public func resolve(with candidate: TransitionCandidate) {
        _ = tracker.resolve(with: candidate)
        referenceSignature = previousSignature
    }

    public func resetTracking() {
        tracker.reset()
        referenceSignature = nil
        confirmedOrientation = nil
        latestObservation = nil
    }

    public var trackingState: TrackingState { tracker.state }
    public var confirmedPosition: ChessPosition? { tracker.confirmedPosition }

    // MARK: Running

    /// Consumes a source until the task is cancelled or the source ends.
    public func run(source: any CameraFrameSource) async {
        loadRecognizers()
        for await frame in source.frames {
            if Task.isCancelled { break }
            let snapshot = process(frame)
            continuation.yield(snapshot)
        }
    }

    /// Processes one frame synchronously (used by `run` and tests).
    public func process(_ frame: CameraFrame) -> PipelineSnapshot {
        let start = ProcessInfo.processInfo.systemUptime
        var timings = StageTimings()
        timings.queue = max(0, (start - frame.arrivalTime) * 1000)
        if frame.source == .iPhoneCamera { timings.transfer = max(0, (frame.arrivalTime - frame.captureTime) * 1000) }

        // 1. Conversion
        var t = ProcessInfo.processInfo.systemUptime
        guard let cg = frame.makeCGImage(maxDimension: configuration.processingDimension),
              let rgba = RGBAImage(cgImage: cg) else {
            return emptySnapshot(frame, timings: timings)
        }
        latestImage = rgba
        latestCGImage = cg
        timings.conversion = elapsed(&t)

        // 2. Board localisation (adaptive: reuse the tracked quad while the scene is steady)
        var detection: BoardDetection?
        if let manual = manualCorners {
            detection = BoardDetection(corners: manual, confidence: 1, method: .manual, latticeSupport: 0, patternScore: 0,
                                       imageSize: CGSize(width: rgba.width, height: rgba.height))
        } else if let last = lastDetection, frame.source != .photo,
                  start - lastFullDetection < configuration.fullDetectionInterval, lastSceneMotion < configuration.tracker.motionThreshold {
            detection = last
            detection?.method = .tracked
        } else {
            detection = detector.detect(in: rgba, cgImage: cg, previous: corners)
            lastFullDetection = start
        }
        timings.detection = elapsed(&t)
        let boardMotion: Double = {
            guard let d = detection, let prev = corners else { return 0 }
            return d.corners.maxDisplacement(to: prev) / max(1, sqrt(d.corners.area) / 8)
        }()
        if let d = detection { corners = d.corners; lastDetection = d } else { lastDetection = nil }

        // 3. Rectified per-square analysis
        var signature: OccupancyAnalyzer.Signature?
        var sceneMotion = 0.0
        var changeFromReference = [Float](repeating: 0, count: 64)
        if let d = detection {
            signature = analyzer.signature(of: rgba, corners: d.corners, timestamp: frame.captureTime)
            if let s = signature, let p = previousSignature {
                sceneMotion = Double(analyzer.change(from: p, to: s).reduce(0, +)) / 64
            }
            if let s = signature, let r = referenceSignature { changeFromReference = analyzer.change(from: r, to: s) }
        }
        previousSignature = signature ?? previousSignature
        lastSceneMotion = sceneMotion
        timings.analysis = elapsed(&t)

        // 4. Temporal tracking
        let evidence = FrameEvidence(timestamp: start, boardFound: detection != nil,
                                     boardConfidence: detection?.confidence ?? 0, boardMotion: boardMotion,
                                     sceneMotion: sceneMotion, changeFromReference: changeFromReference)
        var effects = tracker.ingest(evidence)
        if recognitionDue, tracker.state == .verifyingMove { effects.append(.requestRecognition) }
        recognitionDue = false

        // 5. Recognition only when the tracker asks for it
        var observation: BoardObservation?
        var allEffects: [TrackerEffect] = []
        for effect in effects {
            switch effect {
            case .requestRecognition:
                let rt = ProcessInfo.processInfo.systemUptime
                observation = recognize(rgba, detection: detection)
                timings.recognition = (ProcessInfo.processInfo.systemUptime - rt) * 1000
                if let observation {
                    latestObservation = observation
                    lastOrientationEstimate = orientationEstimator.estimate(
                        observation: observation, signature: signature, prior: confirmedOrientation)
                    let next = tracker.ingest(observation)
                    for e in next {
                        if case .requestRecognition = e { recognitionDue = true } else { allEffects.append(e) }
                    }
                }
            default:
                allEffects.append(effect)
            }
        }
        for effect in allEffects { if case .captureReference = effect { referenceSignature = signature } }

        timings.total = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let report = observation.map { ConfidenceEvaluator.report(for: $0) }
        return PipelineSnapshot(
            sequenceNumber: frame.sequenceNumber, source: frame.source,
            frameSize: CGSize(width: rgba.width, height: rgba.height),
            frameImage: frame.source == .iPhoneCamera ? nil : cg,
            detection: detection, corners: detection?.corners, cornersAreManual: manualCorners != nil,
            trackingState: tracker.state, observation: observation, confidence: report,
            orientation: lastOrientationEstimate, sceneMotion: sceneMotion,
            changedCells: changeFromReference.filter { $0 >= configuration.tracker.cellChangeThreshold }.count,
            timings: timings, effects: allEffects)
    }

    /// Recognises the most recent frame on demand (photo import, "Analyze" button).
    public func recognizeLatest() -> (BoardObservation, OrientationEstimator.Estimate?)? {
        loadRecognizers()
        guard let rgba = latestImage else { return nil }
        guard let obs = recognize(rgba, detection: lastDetection, preferAccurate: true) else { return nil }
        latestObservation = obs
        let signature = corners.flatMap { analyzer.signature(of: rgba, corners: $0, timestamp: 0) }
        let estimate = orientationEstimator.estimate(observation: obs, signature: signature, prior: confirmedOrientation)
        lastOrientationEstimate = estimate
        return (obs, estimate)
    }

    public var latestFrameImage: CGImage? { latestCGImage }
    public var latestCorners: BoardCorners? { corners }

    private func recognize(_ rgba: RGBAImage, detection: BoardDetection?, preferAccurate: Bool = false) -> BoardObservation? {
        loadRecognizers()
        let size = CGSize(width: rgba.width, height: rgba.height)
        let useLite: Bool
        switch configuration.strategy {
        case .lite: useLite = lite != nil
        case .nano: useLite = nano == nil || detection == nil
        case .automatic: useLite = lite != nil && (preferAccurate || tracker.confirmedPosition == nil || detection == nil || nano == nil)
        }
        if useLite, let lite {
            return try? lite.recognize(rgba)
        }
        if let nano, let d = detection {
            let crop = rgba.cropped(to: PerspectiveCorrector.pieceInclusiveCrop(corners: d.corners, imageSize: size))
            return try? nano.recognize(crop)
        }
        return nil
    }

    private func emptySnapshot(_ frame: CameraFrame, timings: StageTimings) -> PipelineSnapshot {
        PipelineSnapshot(sequenceNumber: frame.sequenceNumber, source: frame.source, frameSize: frame.size, frameImage: nil,
                         detection: nil, corners: nil, cornersAreManual: false, trackingState: tracker.state,
                         observation: nil, confidence: nil, orientation: nil, sceneMotion: 0, changedCells: 0,
                         timings: timings, effects: [])
    }

    private func elapsed(_ t: inout TimeInterval) -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        defer { t = now }
        return (now - t) * 1000
    }
}
