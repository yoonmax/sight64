import Foundation

public enum TrackingState: String, Sendable, Codable, CaseIterable {
    case noBoard = "NO_BOARD"
    case detecting = "DETECTING"
    case calibrating = "CALIBRATING"
    case stable = "STABLE"
    case occluded = "OCCLUDED"
    case moveInProgress = "MOVE_IN_PROGRESS"
    case verifyingMove = "VERIFYING_MOVE"
    case positionConfirmed = "POSITION_CONFIRMED"
    case positionUncertain = "POSITION_UNCERTAIN"

    /// Short status text for the UI. Never technical.
    public var userMessage: String {
        switch self {
        case .noBoard: "Board not found"
        case .detecting: "Hold steady — finding the board"
        case .calibrating: "Confirm the position"
        case .stable: "Tracking"
        case .occluded: "Hand over the board"
        case .moveInProgress: "Waiting for the board to stabilize"
        case .verifyingMove: "Checking the move"
        case .positionConfirmed: "Move confirmed"
        case .positionUncertain: "Position needs review"
        }
    }

    /// Recommendations may only be shown or spoken in these states.
    public var allowsRecommendations: Bool { self == .stable || self == .positionConfirmed }
}

/// Per-frame measurements fed to the tracker. Produced by the frame pipeline.
public struct FrameEvidence: Sendable {
    public var timestamp: TimeInterval
    public var boardFound: Bool
    public var boardConfidence: Double
    /// Board corner movement since the previous frame, in square widths.
    public var boardMotion: Double
    /// Mean per-cell appearance change since the previous frame (0...1).
    public var sceneMotion: Double
    /// Per-cell change against the reference captured at the last confirmed position.
    public var changeFromReference: [Float]

    public init(timestamp: TimeInterval, boardFound: Bool, boardConfidence: Double, boardMotion: Double,
                sceneMotion: Double, changeFromReference: [Float]) {
        self.timestamp = timestamp
        self.boardFound = boardFound
        self.boardConfidence = boardConfidence
        self.boardMotion = boardMotion
        self.sceneMotion = sceneMotion
        self.changeFromReference = changeFromReference
    }
}

public enum TrackerEffect: Sendable {
    /// Run the piece recogniser on the current frame.
    case requestRecognition
    /// Capture the current frame's signature as the new comparison reference.
    case captureReference
    /// A move was verified; append it to the game.
    case commitMoves(TransitionCandidate)
    /// The user must resolve an ambiguity or inconsistency.
    case requestReview(reason: String, candidates: [TransitionCandidate])
}

/// The temporal state machine. It never changes the confirmed position on
/// its own evidence alone: a move is committed only after the scene is
/// still, the recogniser has been consulted `confirmationsRequired` times in
/// a row, and every consultation selected the same legal transition.
public struct TemporalTracker: Sendable {
    public struct Configuration: Sendable {
        /// Scene motion above which the board is considered "in motion".
        public var motionThreshold = 0.035
        /// Per-cell change against the reference that counts as "changed".
        public var cellChangeThreshold: Float = 0.12
        /// Changed cells beyond which a hand/arm is assumed to cover the board.
        public var occlusionCellCount = 10
        /// Seconds the scene must stay still before verifying.
        public var settleTime: TimeInterval = 0.45
        /// Seconds without a board before giving up on it.
        public var lostTimeout: TimeInterval = 1.5
        /// Consecutive agreeing recognitions needed to commit a move.
        public var confirmationsRequired = 2
        /// Minimum detector confidence for a usable frame.
        public var minBoardConfidence = 0.35
        /// Seconds between recognitions while waiting for the user to confirm a position.
        public var calibrationInterval: TimeInterval = 1.0
        public init() {}
    }

    public var configuration: Configuration
    public var matcher = TransitionMatcher()
    public private(set) var state: TrackingState = .noBoard
    public private(set) var confirmedPosition: ChessPosition?
    public private(set) var lastDecision: TransitionDecision?
    private var lastBoardSeen: TimeInterval?
    private var stillSince: TimeInterval?
    private var awaitingRecognition = false
    private var pendingMoveKey: String?
    private var pendingAgreements = 0
    private var lastCalibrationRequest: TimeInterval?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Sets (or resets) the verified position, e.g. after the user confirms
    /// a recognised photo or corrects the board.
    public mutating func confirm(_ position: ChessPosition) -> [TrackerEffect] {
        confirmedPosition = position
        state = .stable
        resetPending()
        return [.captureReference]
    }

    public mutating func reset() {
        confirmedPosition = nil
        state = .noBoard
        resetPending()
        lastBoardSeen = nil
        stillSince = nil
    }

    private mutating func resetPending() {
        pendingMoveKey = nil
        pendingAgreements = 0
        awaitingRecognition = false
    }

    // MARK: Frames

    public mutating func ingest(_ e: FrameEvidence) -> [TrackerEffect] {
        guard e.boardFound, e.boardConfidence >= configuration.minBoardConfidence else {
            if let seen = lastBoardSeen, e.timestamp - seen < configuration.lostTimeout {
                if state != .noBoard && state != .detecting { state = .occluded }
            } else {
                state = .noBoard
            }
            stillSince = nil
            return []
        }
        lastBoardSeen = e.timestamp

        let moving = e.sceneMotion > configuration.motionThreshold || e.boardMotion > 0.25
        if moving {
            stillSince = nil
        } else if stillSince == nil {
            stillSince = e.timestamp
        }
        let settled = stillSince.map { e.timestamp - $0 >= configuration.settleTime } ?? false

        guard confirmedPosition != nil else {
            // No verified position yet: wait for a steady view, then ask for a recognition.
            if !settled {
                state = .detecting
                return []
            }
            state = .calibrating
            let due = lastCalibrationRequest.map { e.timestamp - $0 >= configuration.calibrationInterval } ?? true
            guard !awaitingRecognition, due else { return [] }
            awaitingRecognition = true
            lastCalibrationRequest = e.timestamp
            return [.requestRecognition]
        }

        let changed = e.changeFromReference.filter { $0 >= configuration.cellChangeThreshold }.count
        if moving {
            state = changed >= configuration.occlusionCellCount ? .occluded : .moveInProgress
            pendingAgreements = 0
            pendingMoveKey = nil
            return []
        }
        if !settled {
            if state == .stable || state == .positionConfirmed { return [] }
            state = .moveInProgress
            return []
        }
        if changed == 0 {
            if state != .positionUncertain { state = .stable }
            resetPending()
            return []
        }
        if changed >= configuration.occlusionCellCount {
            // Still, but most of the board looks different: likely an occluder
            // resting on the board or a large lighting change.
            state = .occluded
            return []
        }
        if awaitingRecognition { return [] }
        state = state == .positionUncertain ? .positionUncertain : .verifyingMove
        awaitingRecognition = true
        return [.requestRecognition]
    }

    // MARK: Recognition results

    public mutating func ingest(_ observation: BoardObservation) -> [TrackerEffect] {
        awaitingRecognition = false
        guard let confirmed = confirmedPosition else {
            state = .calibrating
            return []
        }
        let decision = matcher.evaluate(from: confirmed, observation: observation)
        lastDecision = decision
        switch decision {
        case .unchanged:
            state = .stable
            pendingMoveKey = nil
            pendingAgreements = 0
            // Appearance changed but the position didn't (lighting, a nudged piece).
            return [.captureReference]
        case .move(let candidate):
            if pendingMoveKey == candidate.id {
                pendingAgreements += 1
            } else {
                pendingMoveKey = candidate.id
                pendingAgreements = 1
            }
            guard pendingAgreements >= configuration.confirmationsRequired else {
                state = .verifyingMove
                awaitingRecognition = true
                return [.requestRecognition]
            }
            confirmedPosition = candidate.resulting
            state = .positionConfirmed
            resetPending()
            return [.commitMoves(candidate), .captureReference]
        case .ambiguous(let candidates):
            state = .positionUncertain
            resetPending()
            return [.requestReview(reason: "Several moves fit what the camera sees.", candidates: candidates)]
        case .inconsistent(let best):
            state = .positionUncertain
            resetPending()
            return [.requestReview(reason: "The board doesn't match a legal move.", candidates: best.map { [$0] } ?? [])]
        }
    }

    /// The user resolved a review by choosing a transition.
    public mutating func resolve(with candidate: TransitionCandidate) -> [TrackerEffect] {
        confirmedPosition = candidate.resulting
        state = .positionConfirmed
        resetPending()
        return [.commitMoves(candidate), .captureReference]
    }
}
