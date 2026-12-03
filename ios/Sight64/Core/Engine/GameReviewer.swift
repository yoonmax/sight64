import Foundation

/// Post-game review: evaluates every position and classifies each move by
/// how much expected score it gave away (from the mover's perspective).
public struct GameReview: Sendable, Hashable {
    public enum Judgement: String, Sendable, Codable, Hashable {
        case best, good, inaccuracy, mistake, blunder, missedMate
        public var symbol: String {
            switch self {
            case .best: "★"
            case .good: ""
            case .inaccuracy: "?!"
            case .mistake: "?"
            case .blunder: "??"
            case .missedMate: "#?"
            }
        }
    }

    public struct MoveReview: Sendable, Hashable, Identifiable {
        public var id: Int { ply }
        public var ply: Int
        public var san: String
        public var mover: PieceColor
        public var evalBefore: EngineScore?
        public var evalAfter: EngineScore?
        public var bestMoveSAN: String?
        /// Expected-score loss for the mover in 0...1.
        public var expectationLoss: Double
        public var judgement: Judgement
        public var isCritical: Bool
    }

    public var moves: [MoveReview]
    public var profile: AnalysisProfile
}

public enum GameReviewer {
    public static func review(_ game: ChessGame, engine: any AnalysisEngine = StockfishEngine.shared,
                              moveTimeMilliseconds: Int = AnalysisProfile.review.defaultMoveTimeMilliseconds,
                              progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> GameReview {
        let positions = game.positions
        var evals: [EngineAnalysis?] = []
        for (i, p) in positions.enumerated() {
            try Task.checkCancellation()
            progress?(i, positions.count)
            if p.legalMoves().isEmpty || !FENManager.issues(in: p).isEmpty {
                evals.append(nil)
                continue
            }
            var last: EngineAnalysis?
            for try await s in engine.search(SearchRequest(stateID: UInt64(1_000_000 + i), position: p, profile: .review,
                                                           moveTimeMilliseconds: moveTimeMilliseconds, multiPV: 1)) {
                last = s
            }
            evals.append(last)
        }
        var reviews: [GameReview.MoveReview] = []
        for (i, record) in game.moves.enumerated() {
            let before = positions[i]
            let mover = before.sideToMove
            let evalBefore = evals[i]?.score
            var evalAfter = evals[i + 1]?.score
            if evalAfter == nil, positions[i + 1].isCheckmate { evalAfter = .mate(mover == .white ? 1 : -1) }
            let best = evals[i]?.bestMove
            let expBefore = evalBefore.map { mover == .white ? $0.whiteExpectation : 1 - $0.whiteExpectation }
            let expAfter = evalAfter.map { mover == .white ? $0.whiteExpectation : 1 - $0.whiteExpectation }
            let loss = max(0, (expBefore ?? 0.5) - (expAfter ?? expBefore ?? 0.5))
            var judgement: GameReview.Judgement
            if best == record.move { judgement = .best }
            else if case .mate(let n)? = evalBefore?.relative(to: mover), n > 0,
                    !(evalAfter.map { if case .mate(let m) = $0.relative(to: mover), m > 0 { true } else { false } } ?? false) {
                judgement = .missedMate
            } else if loss >= 0.2 { judgement = .blunder }
            else if loss >= 0.1 { judgement = .mistake }
            else if loss >= 0.05 { judgement = .inaccuracy }
            else { judgement = .good }
            let critical = judgement == .blunder || judgement == .missedMate
                || (evals[i]?.lines.count ?? 0) > 0 && loss >= 0.1
            reviews.append(GameReview.MoveReview(
                ply: i + 1, san: record.san, mover: mover, evalBefore: evalBefore, evalAfter: evalAfter,
                bestMoveSAN: best.map { before.san(for: $0) }, expectationLoss: loss, judgement: judgement,
                isCritical: critical))
        }
        progress?(positions.count, positions.count)
        return GameReview(moves: reviews, profile: .review)
    }
}
