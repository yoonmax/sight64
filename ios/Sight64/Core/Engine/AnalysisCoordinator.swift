import Foundation
import Observation

/// A verified position with a unique, monotonically increasing ID. Every
/// engine request and result carries the ID it was computed for.
public struct PositionState: Sendable, Hashable {
    public let id: UInt64
    public let position: ChessPosition
    public let verifiedAt: Date
}

public struct Recommendation: Sendable, Hashable, Identifiable {
    public var id: String { "\(stateID)-\(move.uci)" }
    public let stateID: UInt64
    public let fen: String
    public let move: Move
    public let san: String
    public let spoken: String
    public let score: EngineScore?
    public let depth: Int
    public let createdAt: Date
}

public enum AnalysisStatus: Sendable, Equatable {
    case engineStarting
    case idle
    case searching(depth: Int)
    case ready
    /// Analysis is blocked; the message is shown to the user as-is.
    case unavailable(String)
    case failed(String)

    public var message: String {
        switch self {
        case .engineStarting: "Starting Stockfish"
        case .idle: "Ready"
        case .searching(let d): d > 0 ? "Analyzing — depth \(d)" : "Analyzing"
        case .ready: "Analysis complete"
        case .unavailable(let m): m
        case .failed(let m): "Analysis unavailable — \(m)"
        }
    }
}

/// Coordinates Stockfish with the verified game state.
///
/// Invariants (tested in `AnalysisCoordinatorTests`):
/// * A new verified position cancels the search for the previous one.
/// * Results whose `stateID` is not the current state are discarded.
/// * A recommendation is published (and may be spoken) only for the current
///   verified position, after the search completes, and only while the
///   safety gate allows recommendations.
@MainActor
@Observable
public final class AnalysisCoordinator {
    public private(set) var currentState: PositionState?
    public private(set) var analysis: EngineAnalysis?
    public private(set) var status: AnalysisStatus = .engineStarting
    public private(set) var recommendation: Recommendation?
    public private(set) var discardedStaleResults = 0
    public private(set) var engineName: String?
    public var profile: AnalysisProfile = .balanced
    public var moveTimeOverride: [AnalysisProfile: Int] = [:]
    public var multiPVOverride: [AnalysisProfile: Int] = [:]

    /// Called with each new recommendation (e.g. to speak it). The coordinator
    /// re-checks currency right before calling.
    @ObservationIgnored public var onRecommendation: ((Recommendation) -> Void)?
    /// Additional safety conditions supplied by the session (board visible,
    /// orientation confirmed, …). Returns a user-facing reason when blocked.
    @ObservationIgnored public var safetyGate: () -> String? = { nil }

    @ObservationIgnored private let engine: any AnalysisEngine
    @ObservationIgnored private var nextID: UInt64 = 1
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(engine: any AnalysisEngine = StockfishEngine.shared) {
        self.engine = engine
    }

    public func startEngine(configuration: EngineConfiguration = EngineConfiguration()) async {
        status = .engineStarting
        do {
            try await engine.startEngine(configuration: configuration)
            engineName = await engine.name
            status = .idle
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    public func reconfigure(_ configuration: EngineConfiguration) async {
        cancelSearch()
        do { try await engine.reconfigure(configuration) } catch { status = .failed(error.localizedDescription) }
    }

    /// Publishes a new verified position (or `nil` when the position is no
    /// longer verified). Always invalidates older analysis.
    @discardableResult
    public func setVerifiedPosition(_ position: ChessPosition?) -> UInt64? {
        cancelSearch()
        recommendation = nil
        analysis = nil
        guard let position else {
            currentState = nil
            if case .failed = status {} else { status = .idle }
            return nil
        }
        let id = nextID
        nextID += 1
        currentState = PositionState(id: id, position: position, verifiedAt: Date())
        if case .failed = status {} else { status = .idle }
        return id
    }

    /// Requests analysis of the current verified position.
    public func analyzeCurrentPosition(profile requested: AnalysisProfile? = nil) {
        guard let state = currentState else {
            status = .unavailable("Position needs review")
            return
        }
        if let blocked = safetyGate() {
            status = .unavailable(blocked)
            return
        }
        let issues = FENManager.issues(in: state.position)
        guard issues.isEmpty else {
            status = .unavailable(issues.first!.description)
            return
        }
        if state.position.legalMoves().isEmpty {
            status = .unavailable(state.position.isInCheck ? "Checkmate — no moves to analyze" : "Stalemate — no moves to analyze")
            return
        }
        let profile = requested ?? self.profile
        cancelSearch()
        let request = SearchRequest(stateID: state.id, position: state.position, profile: profile,
                                    moveTimeMilliseconds: moveTimeOverride[profile], multiPV: multiPVOverride[profile])
        status = .searching(depth: 0)
        let stream = engine.search(request)
        searchTask = Task { [weak self] in
            do {
                for try await snapshot in stream {
                    guard let self else { return }
                    self.receive(snapshot)
                }
            } catch {
                guard let self, self.currentState?.id == state.id else { return }
                self.status = .failed(error.localizedDescription)
            }
        }
    }

    /// Stops the running search (if any). Keeps the last completed analysis.
    public func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        if case .searching = status { status = .idle }
    }

    /// Marks analysis unavailable (e.g. the tracker lost confidence) without
    /// discarding the verified position.
    public func suspend(reason: String) {
        cancelSearch()
        recommendation = nil
        status = .unavailable(reason)
    }

    func receive(_ snapshot: EngineAnalysis) {
        guard snapshot.stateID == currentState?.id, let state = currentState else {
            discardedStaleResults += 1
            return
        }
        analysis = snapshot
        switch snapshot.status {
        case .searching:
            status = .searching(depth: snapshot.depth)
        case .cancelled:
            status = .idle
        case .completed:
            status = .ready
            guard let move = snapshot.bestMove, state.position.isLegal(move) else { return }
            if let blocked = safetyGate() {
                status = .unavailable(blocked)
                return
            }
            let rec = Recommendation(
                stateID: state.id, fen: state.position.fen, move: move, san: state.position.san(for: move),
                spoken: MoveSpeech.phrase(for: move, in: state.position), score: snapshot.score,
                depth: snapshot.depth, createdAt: Date())
            recommendation = rec
            onRecommendation?(rec)
        }
    }

    /// True if `recommendation` is still valid for the current verified position.
    public func isCurrent(_ recommendation: Recommendation) -> Bool {
        recommendation.stateID == currentState?.id && safetyGate() == nil
    }
}

/// Abstraction over the engine so the coordinator can be tested with
/// deterministic fakes as well as real Stockfish.
public protocol AnalysisEngine: Sendable {
    func startEngine(configuration: EngineConfiguration) async throws
    func reconfigure(_ configuration: EngineConfiguration) async throws
    func search(_ request: SearchRequest) -> AsyncThrowingStream<EngineAnalysis, Error>
    var name: String? { get async }
}

extension StockfishEngine: AnalysisEngine {
    public func startEngine(configuration: EngineConfiguration) async throws {
        guard let dir = EngineResources.networkDirectory() else {
            throw EngineError.networkMissing(StockfishEngine.networkFileName)
        }
        try await start(networkDirectory: dir, configuration: configuration)
    }

    public func reconfigure(_ configuration: EngineConfiguration) async throws { try await configure(configuration) }

    public nonisolated func search(_ request: SearchRequest) -> AsyncThrowingStream<EngineAnalysis, Error> { analyze(request) }

    public var name: String? { engineName }
}
