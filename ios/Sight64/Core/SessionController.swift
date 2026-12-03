import CoreGraphics
import Foundation
import Observation

/// What the recogniser proposes when no position is verified yet. The user
/// confirms it (fixing squares, orientation and the FEN fields a camera
/// can't see) before anything is analysed.
public struct CalibrationProposal: Sendable {
    public var placement: BoardPlacement
    public var confidence: ConfidenceReport?
    public var orientation: OrientationEstimator.Estimate?
    public var isStandardStart: Bool
    public var suggestedCastling: CastlingRights
    public var modelName: String
}

public struct ReviewRequest: Sendable, Identifiable {
    public let id = UUID()
    public var reason: String
    public var candidates: [TransitionCandidate]
}

public struct PuzzleResult: Sendable, Hashable {
    public var playedSAN: String
    public var engineSAN: String
    public var matched: Bool
    public var expectationLoss: Double?
}

/// The application's central state: one chess session, whatever the camera.
@MainActor
@Observable
public final class SessionController {
    // Public state
    public var settings: AppSettings { didSet { settingsChanged(oldValue) } }
    public private(set) var game = ChessGame()
    public private(set) var recommendations: [RecommendationRecord] = []
    public private(set) var sourceKind: CameraSourceKind?
    public private(set) var sourceState: SourceConnectionState = .idle
    public private(set) var snapshot: PipelineSnapshot?
    public private(set) var trackingState: TrackingState = .noBoard
    public private(set) var proposal: CalibrationProposal?
    public private(set) var pendingReview: ReviewRequest?
    public private(set) var orientation: BoardOrientation?
    public private(set) var isPracticeActive = false
    public private(set) var lastAction: (AnalysisAction, String, Date)?
    public private(set) var puzzleResult: PuzzleResult?
    public private(set) var savedSessions: [SavedSession] = []
    public private(set) var review: GameReview?
    public private(set) var reviewProgress: Double?
    public private(set) var installedModels: [RecognitionModel] = []
    public var errorMessage: String?
    /// True when the user is driving the board by hand (no camera verification needed).
    public private(set) var isManualBoard = true

    public let coordinator: AnalysisCoordinator
    public let speech: SpeechManager
    public let simulatedInput = SimulatedInputAdapter()
    @ObservationIgnored public private(set) var router: AnalysisActionRouter!
    @ObservationIgnored public private(set) var currentSource: (any CameraFrameSource)?

    @ObservationIgnored private var pipeline: FrameProcessingPipeline
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var hiddenPuzzleRecommendation: Recommendation?

    public init(engine: any AnalysisEngine = StockfishEngine.shared, store: SessionStore = SessionStore(),
                settings: AppSettings = .load()) {
        self.settings = settings
        self.store = store
        coordinator = AnalysisCoordinator(engine: engine)
        speech = SpeechManager()
        var config = PipelineConfiguration()
        config.strategy = settings.recognitionStrategy
        config.tracker.confirmationsRequired = settings.confirmationsRequired
        config.tracker.settleTime = settings.settleTime
        pipeline = FrameProcessingPipeline(configuration: config)
        speech.settings = settings.speech
        router = AnalysisActionRouter(mapping: settings.inputMapping) { [weak self] action, origin in
            Task { @MainActor in self?.perform(action, origin: origin) }
        }
        router.attach(simulatedInput)
        coordinator.safetyGate = { [weak self] in self?.recommendationBlocker }
        coordinator.onRecommendation = { [weak self] rec in self?.handleRecommendation(rec) }
        speech.isCurrent = { [weak self] rec in self?.coordinator.isCurrent(rec) ?? false }
        applyAnalysisSettings()
        coordinator.setVerifiedPosition(game.currentPosition)
    }

    // MARK: Startup

    public func start() async {
        await coordinator.startEngine(configuration: settings.engineConfiguration)
        await pipeline.loadRecognizers()
        installedModels = await pipeline.installedModels
        savedSessions = await store.loadAll()
    }

    // MARK: Safety gate (requirement: never recommend from an unverified state)

    /// A user-facing reason why a recommendation must not be shown, or nil.
    public var recommendationBlocker: String? {
        if pendingReview != nil { return "Position needs review" }
        if isManualBoard { return nil }
        guard orientation != nil else { return "Confirm orientation" }
        switch trackingState {
        case .noBoard: return "Board not found"
        case .detecting: return "Move camera closer"
        case .calibrating: return "Confirm the position"
        case .occluded: return "Hand over the board"
        case .moveInProgress: return "Waiting for the board to stabilize"
        case .verifyingMove: return "Checking the move"
        case .positionUncertain: return "Position needs review"
        case .stable, .positionConfirmed: return nil
        }
    }

    // MARK: Sources

    public func startSource(_ source: any CameraFrameSource) async {
        await stopSource()
        currentSource = source
        sourceKind = source.kind
        isManualBoard = false
        proposal = nil
        await pipeline.resetTracking()
        orientation = nil
        trackingState = .noBoard
        coordinator.suspend(reason: "Board not found")
        stateTask = Task { [weak self] in
            for await state in source.states { self?.sourceState = state }
        }
        snapshotTask = Task { [weak self, pipeline] in
            for await snap in pipeline.snapshots { self?.handle(snap) }
        }
        runTask = Task.detached(priority: .userInitiated) { [pipeline] in await pipeline.run(source: source) }
        do {
            try await source.start()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func stopSource() async {
        runTask?.cancel()
        if let s = currentSource { await s.stop() }
        snapshotTask?.cancel()
        stateTask?.cancel()
        runTask = nil
        currentSource = nil
        sourceKind = nil
        sourceState = .idle
    }

    /// Imports a photo and runs it through the real pipeline.
    public func importPhoto(_ image: CGImage) async {
        await startSource(PhotoFrameSource(image: image))
    }

    public func setManualCorners(_ corners: BoardCorners?) async {
        await pipeline.setManualCorners(corners)
        if let photo = currentSource as? PhotoFrameSource { photo.emitAgain() }
    }

    /// Runs the accurate recogniser on the latest frame and opens calibration.
    public func recognizeNow() async {
        guard let (obs, estimate) = await pipeline.recognizeLatest() else {
            errorMessage = installedModels.isEmpty ? "No recognition model installed — see Settings ▸ Recognition." : "Board not found"
            return
        }
        proposal = makeProposal(obs, estimate)
    }

    public var latestFrameImage: CGImage? { snapshot?.frameImage }

    // MARK: Snapshots

    private func handle(_ snap: PipelineSnapshot) {
        snapshot = snap
        let previous = trackingState
        trackingState = snap.trackingState
        if let obs = snap.observation, snap.trackingState == .calibrating {
            proposal = makeProposal(obs, snap.orientation)
        }
        for effect in snap.effects {
            switch effect {
            case .commitMoves(let candidate): commit(candidate, source: .vision)
            case .requestReview(let reason, let candidates):
                pendingReview = ReviewRequest(reason: reason, candidates: candidates)
                speech.stop()
                coordinator.suspend(reason: "Position needs review")
            case .captureReference, .requestRecognition: break
            }
        }
        if previous != trackingState {
            if !trackingState.allowsRecommendations {
                if coordinator.recommendation != nil || { if case .searching = coordinator.status { true } else { false } }() {
                    speech.stop()
                    coordinator.suspend(reason: recommendationBlocker ?? trackingState.userMessage)
                }
            } else if case .unavailable = coordinator.status, orientation != nil {
                coordinator.setVerifiedPosition(game.currentPosition)
                if isPracticeActive { coordinator.analyzeCurrentPosition() }
            }
        }
    }

    private func makeProposal(_ obs: BoardObservation, _ estimate: OrientationEstimator.Estimate?) -> CalibrationProposal {
        let placement = obs.argmaxPlacement
        return CalibrationProposal(
            placement: placement, confidence: ConfidenceEvaluator.report(for: obs, reviewThreshold: settings.reviewThreshold),
            orientation: estimate, isStandardStart: placement == .standardStart,
            suggestedCastling: FENManager.plausibleCastlingRights(for: placement), modelName: obs.source)
    }

    // MARK: Calibration & manual board

    /// Confirms a position the user has checked. Starts a new game from it
    /// unless it equals the current game position.
    public func confirmPosition(_ position: ChessPosition, orientation: BoardOrientation) async throws {
        let issues = FENManager.issues(in: position)
        guard issues.isEmpty else { throw FENManager.ValidationError(issues: issues) }
        if position.fen != game.currentPosition.fen {
            startNewGame(from: position)
        }
        self.orientation = orientation
        proposal = nil
        pendingReview = nil
        await pipeline.confirm(position: position, orientation: orientation)
        trackingState = await pipeline.trackingState
        let id = coordinator.setVerifiedPosition(position)
        speech.positionChanged(to: id)
        if isPracticeActive || settings.trigger == .puzzle { coordinator.analyzeCurrentPosition() }
    }

    /// Switches to manual board mode (no camera) and sets a position.
    public func setManualPosition(_ position: ChessPosition) throws {
        let issues = FENManager.issues(in: position)
        guard issues.isEmpty else { throw FENManager.ValidationError(issues: issues) }
        isManualBoard = true
        pendingReview = nil
        startNewGame(from: position)
        let id = coordinator.setVerifiedPosition(position)
        speech.positionChanged(to: id)
    }

    public func startNewGame(from position: ChessPosition = .standard) {
        if settings.saveSessionsAutomatically, !game.moves.isEmpty { Task { await saveSession() } }
        game = ChessGame(initialPosition: position)
        recommendations = []
        review = nil
        puzzleResult = nil
        sessionID = UUID()
        Task { try? await (coordinatorEngine)?.newGame() }
    }

    private var coordinatorEngine: StockfishEngine? { StockfishEngine.shared }

    /// Plays a move entered on the digital board.
    public func playManualMove(_ move: Move) {
        let before = game.currentPosition
        guard before.isLegal(move) else { return }
        let candidate = TransitionCandidate(moves: [move], san: [before.san(for: move)],
                                            resulting: before.applyingUnchecked(move), logLikelihood: 0, posterior: 1,
                                            contradictions: [])
        commit(candidate, source: .manual)
        if !isManualBoard { Task { await pipeline.resolve(with: candidate) } }
    }

    public func undoLastMove() async {
        guard game.undo() != nil else { return }
        let position = game.currentPosition
        if !isManualBoard, let o = orientation { await pipeline.confirm(position: position, orientation: o) }
        let id = coordinator.setVerifiedPosition(position)
        speech.positionChanged(to: id)
    }

    /// Replaces the move at `ply` (1-based) and drops everything after it.
    public func correctMove(atPly ply: Int, with move: Move) async throws {
        game.truncate(toPly: ply - 1)
        try game.play(move, source: .manual)
        let position = game.currentPosition
        if !isManualBoard, let o = orientation { await pipeline.confirm(position: position, orientation: o) }
        let id = coordinator.setVerifiedPosition(position)
        speech.positionChanged(to: id)
    }

    public func resolveReview(with candidate: TransitionCandidate) async {
        pendingReview = nil
        await pipeline.resolve(with: candidate)
        commit(candidate, source: .manual)
    }

    public func dismissReview() { pendingReview = nil }

    public func rotateOrientation() async {
        let next = (orientation ?? .whiteAtBottom).rotated(by: 2)
        orientation = next
        await pipeline.confirm(position: game.currentPosition, orientation: next)
    }

    private func commit(_ candidate: TransitionCandidate, source: MoveSource) {
        let before = game.currentPosition
        for move in candidate.moves {
            do {
                try game.play(move, source: source,
                              confidence: source == .vision ? candidate.posterior : nil)
            } catch {
                errorMessage = "Rejected illegal move \(move.uci)"
                return
            }
        }
        pendingReview = nil
        let id = coordinator.setVerifiedPosition(game.currentPosition)
        speech.positionChanged(to: id)
        if settings.trigger == .puzzle, let hidden = hiddenPuzzleRecommendation, hidden.fen == before.fen,
           let played = candidate.moves.first {
            puzzleResult = PuzzleResult(playedSAN: before.san(for: played), engineSAN: hidden.san,
                                        matched: played == hidden.move, expectationLoss: nil)
            hiddenPuzzleRecommendation = nil
        }
        if isPracticeActive || settings.trigger == .puzzle { coordinator.analyzeCurrentPosition() }
        if settings.saveSessionsAutomatically { Task { await saveSession() } }
    }

    // MARK: Analysis & recommendations

    private func handleRecommendation(_ rec: Recommendation) {
        if settings.trigger == .puzzle && isUsersTurn(rec) {
            hiddenPuzzleRecommendation = rec
            return
        }
        recommendations.append(RecommendationRecord(ply: game.moves.count, fen: rec.fen, san: rec.san, uci: rec.move.uci,
                                                    score: rec.score, depth: rec.depth, createdAt: rec.createdAt))
        game.setEvaluation(rec.score, forPly: game.moves.count)
        if speech.settings.autoSpeak && shouldSpeak(rec) { speech.announce(rec) }
    }

    private func isUsersTurn(_ rec: Recommendation) -> Bool {
        guard let p = try? ChessPosition(fen: rec.fen) else { return true }
        switch settings.playerColor {
        case .both: return true
        case .white: return p.sideToMove == .white
        case .black: return p.sideToMove == .black
        }
    }

    private func shouldSpeak(_ rec: Recommendation) -> Bool {
        guard settings.playerColor != .both, let p = try? ChessPosition(fen: rec.fen) else { return true }
        return (settings.playerColor == .white) == (p.sideToMove == .white)
    }

    /// The recommendation that may be displayed right now (nil if blocked or stale).
    public var visibleRecommendation: Recommendation? {
        guard let rec = coordinator.recommendation, coordinator.isCurrent(rec) else { return nil }
        if settings.trigger == .puzzle && hiddenPuzzleRecommendation?.id == rec.id { return nil }
        return rec
    }

    public func revealPuzzleAnswer() {
        guard let hidden = hiddenPuzzleRecommendation, coordinator.isCurrent(hidden) else { return }
        hiddenPuzzleRecommendation = nil
        speech.announce(hidden, force: true)
    }

    public var isPuzzleWaitingForMove: Bool { hiddenPuzzleRecommendation != nil }

    // MARK: Actions

    public func perform(_ action: AnalysisAction, origin: String = "screen") {
        lastAction = (action, origin, Date())
        switch action {
        case .analyzeCurrentPosition:
            if coordinator.currentState == nil, proposal == nil, currentSource != nil {
                Task { await recognizeNow() }
                return
            }
            coordinator.analyzeCurrentPosition()
            if let blocked = recommendationBlocker { speech.say(blocked) }
        case .repeatRecommendation:
            if let rec = visibleRecommendation { speech.announce(rec, force: true) }
            else { speech.say(recommendationBlocker ?? "No recommendation yet") }
        case .startPracticeAnalysis:
            isPracticeActive = true
            coordinator.analyzeCurrentPosition()
        case .stopAnalysis:
            isPracticeActive = false
            coordinator.cancelSearch()
            speech.stop()
        case .toggleAudio:
            settings.speech.isMuted.toggle()
            if settings.speech.isMuted { speech.stop() }
        case .confirmBoard:
            guard let proposal, let o = proposal.orientation?.orientation ?? orientation else { return }
            if proposal.isStandardStart {
                Task { try? await confirmPosition(.standard, orientation: o) }
            }
        case .requestRecalibration:
            Task {
                await pipeline.resetTracking()
                await pipeline.setManualCorners(nil)
                orientation = nil
                proposal = nil
                coordinator.suspend(reason: "Confirm the position")
            }
        }
    }

    public func setPracticeActive(_ active: Bool) { perform(active ? .startPracticeAnalysis : .stopAnalysis) }

    // MARK: Opt-in data collection

    public private(set) var savedExampleCount = 0

    /// Saves the current frame with the *verified* position as its label.
    /// Only possible when the user enabled collection in Settings ▸ Privacy.
    public func saveExample() async {
        guard settings.allowDataCollection else {
            errorMessage = "Turn on Settings ▸ Privacy ▸ Allow saving example images first."
            return
        }
        guard let image = await pipeline.latestFrameImage, !isManualBoard else { return }
        let corners = await pipeline.latestCorners
        let predicted = proposal?.placement
        do {
            try await DatasetCollector().save(image: image, placement: game.currentPosition.placement, corners: corners,
                                              orientation: orientation, source: sourceKind ?? .photo, corrections: [],
                                              modelPrediction: predicted)
            savedExampleCount = await DatasetCollector().count()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Review & persistence

    public func runReview() async {
        reviewProgress = 0
        defer { reviewProgress = nil }
        coordinator.cancelSearch()
        do {
            review = try await GameReviewer.review(game, moveTimeMilliseconds: settings.moveTimes[AnalysisProfile.review.rawValue]
                                                   ?? AnalysisProfile.review.defaultMoveTimeMilliseconds) { done, total in
                Task { @MainActor in self.reviewProgress = Double(done) / Double(max(total, 1)) }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveSession() async {
        let title = game.moves.isEmpty ? "Position study" : "\(game.moves.count) moves · \(game.outcome.summary)"
        let s = SavedSession(id: sessionID, title: title, source: sourceKind ?? .photo, game: game,
                             recommendations: recommendations)
        try? await store.save(s)
        savedSessions = await store.loadAll()
    }

    public func deleteSession(_ id: UUID) async {
        try? await store.delete(id)
        savedSessions = await store.loadAll()
    }

    public func loadSession(_ s: SavedSession) {
        sessionID = s.id
        game = s.game
        recommendations = s.recommendations
        isManualBoard = true
        let id = coordinator.setVerifiedPosition(game.currentPosition)
        speech.positionChanged(to: id)
    }

    public func exportPGN() throws -> URL {
        try SessionStore.exportFile(named: "sight64-\(Self.fileStamp()).pgn", contents: PGNManager.export(game))
    }

    public func exportFEN() throws -> URL {
        try SessionStore.exportFile(named: "sight64-\(Self.fileStamp()).fen", contents: game.currentPosition.fen + "\n")
    }

    static func fileStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    // MARK: Settings

    private func settingsChanged(_ old: AppSettings) {
        settings.save()
        speech.settings = settings.speech
        router?.mapping = settings.inputMapping
        applyAnalysisSettings()
        if old.recognitionStrategy != settings.recognitionStrategy {
            let s = settings.recognitionStrategy
            Task { await pipeline.setStrategy(s) }
        }
        if old.engineThreads != settings.engineThreads || old.engineHashMB != settings.engineHashMB {
            let c = settings.engineConfiguration
            Task { await coordinator.reconfigure(c) }
        }
    }

    private func applyAnalysisSettings() {
        coordinator.profile = settings.profile
        var times: [AnalysisProfile: Int] = [:]
        var pvs: [AnalysisProfile: Int] = [:]
        for p in AnalysisProfile.allCases {
            if let t = settings.moveTimes[p.rawValue] { times[p] = t }
            if let m = settings.multiPV[p.rawValue] { pvs[p] = m }
        }
        coordinator.moveTimeOverride = times
        coordinator.multiPVOverride = pvs
    }
}
