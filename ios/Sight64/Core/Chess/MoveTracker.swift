import Foundation

/// One hypothesis for what happened on the board since the last confirmed position.
public struct TransitionCandidate: Sendable, Identifiable {
    public var id: String { moves.map(\.uci).joined(separator: " ").isEmpty ? "none" : moves.map(\.uci).joined(separator: " ") }
    /// Empty = no move; one move normally; two when both sides moved between looks.
    public var moves: [Move]
    public var san: [String]
    public var resulting: ChessPosition
    public var logLikelihood: Double
    public var posterior: Double
    /// Squares where the observation strongly disagrees with this hypothesis.
    public var contradictions: [Square]
}

public enum TransitionDecision: Sendable {
    /// The board still shows the confirmed position.
    case unchanged(confidence: Double)
    /// A legal move (or two) explains the observation with high confidence.
    case move(TransitionCandidate)
    /// Several legal moves explain the observation about equally well.
    case ambiguous([TransitionCandidate])
    /// No legal successor matches: a lifted piece, an occlusion, an illegal
    /// move or a recognition error. The confirmed position is kept.
    case inconsistent(best: TransitionCandidate?)
}

/// Matches observations against legal successor positions so that the
/// camera can never introduce an illegal or unverified position.
public struct TransitionMatcher: Sendable {
    /// Minimum posterior for automatic acceptance.
    public var acceptPosterior = 0.97
    /// A square "strongly contradicts" a hypothesis when the observation puts
    /// at least this much probability on a different class.
    public var contradictionProbability: Float = 0.8
    /// Tolerated strong contradictions on squares the move does not touch.
    public var maxContradictions = 1
    /// Log-prior penalty for explaining an observation with two plies.
    public var twoPlyPenalty = 6.0
    public var allowTwoPly = true

    public init() {}

    public func evaluate(from confirmed: ChessPosition, observation: BoardObservation) -> TransitionDecision {
        var candidates: [TransitionCandidate] = [candidate(moves: [], san: [], resulting: confirmed, observation: observation, prior: 0)]
        let firstMoves = confirmed.legalMoves()
        for m in firstMoves {
            let next = confirmed.applyingUnchecked(m)
            candidates.append(candidate(moves: [m], san: [confirmed.san(for: m)], resulting: next, observation: observation, prior: 0))
        }
        if allowTwoPly {
            // Only expand the most plausible first moves to keep this cheap.
            let topSingles = candidates.dropFirst().sorted { $0.logLikelihood > $1.logLikelihood }.prefix(6)
            for single in topSingles {
                let mid = single.resulting
                for m2 in mid.legalMoves() {
                    let end = mid.applyingUnchecked(m2)
                    candidates.append(candidate(moves: single.moves + [m2], san: single.san + [mid.san(for: m2)],
                                                resulting: end, observation: observation, prior: -twoPlyPenalty))
                }
            }
        }
        // Posterior via softmax over log-likelihoods (+ priors already folded in).
        let maxLL = candidates.map(\.logLikelihood).max() ?? 0
        let z = candidates.reduce(0.0) { $0 + exp($1.logLikelihood - maxLL) }
        for i in candidates.indices { candidates[i].posterior = exp(candidates[i].logLikelihood - maxLL) / z }
        candidates.sort { $0.posterior > $1.posterior }

        let best = candidates[0]
        let touched = Set(best.moves.flatMap { touchedSquares($0, in: confirmed) })
        let untouchedContradictions = best.contradictions.filter { !touched.contains($0) }
        let touchedContradictions = best.contradictions.filter { touched.contains($0) }
        guard untouchedContradictions.count <= maxContradictions, touchedContradictions.isEmpty else {
            return .inconsistent(best: best)
        }
        if best.posterior >= acceptPosterior {
            return best.moves.isEmpty ? .unchanged(confidence: best.posterior) : .move(best)
        }
        let plausible = candidates.prefix { $0.posterior >= 0.02 }
        if plausible.count >= 2 { return .ambiguous(Array(plausible.prefix(5))) }
        return .inconsistent(best: best)
    }

    private func candidate(moves: [Move], san: [String], resulting: ChessPosition,
                           observation: BoardObservation, prior: Double) -> TransitionCandidate {
        let ll = observation.logLikelihood(of: resulting.placement) + prior
        var contradictions: [Square] = []
        for s in Square.all {
            let expected = SquareClass(piece: resulting.placement[s])
            if observation.hasPieceIdentity {
                if let (top, p) = observation.ranked(at: s).first, top != expected, p >= contradictionProbability {
                    contradictions.append(s)
                }
            } else {
                let occ = observation.occupancy[s.index]
                let expectOccupied = expected != .empty
                if (expectOccupied && occ <= 1 - contradictionProbability) || (!expectOccupied && occ >= contradictionProbability) {
                    contradictions.append(s)
                }
            }
        }
        return TransitionCandidate(moves: moves, san: san, resulting: resulting, logLikelihood: ll, posterior: 0,
                                   contradictions: contradictions)
    }

    func touchedSquares(_ move: Move, in position: ChessPosition) -> [Square] {
        var squares = [move.from, move.to]
        if position.isCastling(move) {
            let rank = move.from.rank
            squares += move.to.file == 6 ? [Square(file: 7, rank: rank), Square(file: 5, rank: rank)]
                                         : [Square(file: 0, rank: rank), Square(file: 3, rank: rank)]
        }
        if position.isEnPassant(move) { squares.append(Square(file: move.to.file, rank: move.from.rank)) }
        return squares
    }
}
