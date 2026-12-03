import Foundation

/// An engine evaluation, always stored from **White's** perspective so it can
/// never be shown with the wrong sign. UCI reports scores from the side to
/// move; `UCIInfo.normalized(sideToMove:)` performs the conversion.
public enum EngineScore: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Centipawns; positive favours White.
    case centipawns(Int)
    /// Moves to mate; positive means White mates, negative means Black mates.
    /// 0 means the side to move is already checkmated.
    case mate(Int)

    public var description: String { displayString }

    /// "+0.34", "−1.20", "M3" (White mates), "−M2" (Black mates).
    public var displayString: String {
        switch self {
        case .centipawns(let cp):
            let pawns = Double(cp) / 100
            let sign = cp > 0 ? "+" : (cp < 0 ? "−" : "")
            return sign + String(format: "%.2f", abs(pawns))
        case .mate(let n):
            return n >= 0 ? "M\(n)" : "−M\(abs(n))"
        }
    }

    /// PGN `%eval` format: "0.34", "-1.20", "#3", "#-2".
    public var pgnEvalString: String {
        switch self {
        case .centipawns(let cp): String(format: "%.2f", Double(cp) / 100)
        case .mate(let n): "#\(n)"
        }
    }

    /// Plain-language reading for VoiceOver and speech.
    public var spokenDescription: String {
        switch self {
        case .centipawns(let cp):
            if abs(cp) < 30 { return "about equal" }
            let side = cp > 0 ? "White" : "Black"
            return "\(side) is better by \(String(format: "%.1f", Double(abs(cp)) / 100)) pawns"
        case .mate(let n):
            if n == 0 { return "checkmate" }
            return "\(n > 0 ? "White" : "Black") mates in \(abs(n))"
        }
    }

    /// Expected score for White in 0...1, using a logistic curve on
    /// centipawns. This is an approximation for the evaluation bar only;
    /// when the engine reports WDL, `EngineLine.wdl` is preferred.
    public var whiteExpectation: Double {
        switch self {
        case .centipawns(let cp): 1 / (1 + exp(-Double(cp) / 250))
        case .mate(let n): n > 0 ? 1 : (n < 0 ? 0 : 0.5)
        }
    }

    /// Sort key from White's perspective (mates dominate centipawns).
    public var sortValue: Int {
        switch self {
        case .centipawns(let cp): cp
        case .mate(let n): n > 0 ? 100_000 - n : (n < 0 ? -100_000 - n : 0)
        }
    }

    /// Score from the perspective of `color` (positive = good for `color`).
    public func relative(to color: PieceColor) -> EngineScore {
        guard color == .black else { return self }
        switch self {
        case .centipawns(let cp): return .centipawns(-cp)
        case .mate(let n): return .mate(-n)
        }
    }
}

/// Win/draw/loss estimate in permille, from White's perspective.
public struct WinDrawLoss: Sendable, Hashable, Codable {
    public var win: Int
    public var draw: Int
    public var loss: Int
}

public struct EngineLine: Sendable, Hashable, Codable, Identifiable {
    public var id: Int { multipv }
    public var multipv: Int
    public var depth: Int
    public var selectiveDepth: Int?
    /// White's perspective.
    public var score: EngineScore
    /// True when Stockfish marked the score as a lower/upper bound.
    public var isBound: Bool
    public var wdl: WinDrawLoss?
    public var pv: [Move]
    /// SAN for the principal variation, computed against the analysed position.
    public var pvSAN: [String]
}

public enum SearchStatus: Sendable, Hashable, Codable {
    case searching
    case completed
    case cancelled
}

/// A snapshot of a Stockfish search tied to one verified position state.
public struct EngineAnalysis: Sendable, Hashable, Codable {
    /// The `PositionStateID` this analysis belongs to. Results whose state is
    /// no longer current must be discarded.
    public var stateID: UInt64
    public var fen: String
    public var profile: AnalysisProfile
    public var lines: [EngineLine]
    public var bestMove: Move?
    public var nodes: Int
    public var nodesPerSecond: Int
    public var elapsedMilliseconds: Int
    public var status: SearchStatus
    public var tablebaseHits: Int

    public var depth: Int { lines.first?.depth ?? 0 }
    public var primaryLine: EngineLine? { lines.first }
    public var score: EngineScore? { primaryLine?.score }
}

/// Search budgets. Values are defaults; all are adjustable in Settings.
public enum AnalysisProfile: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case fast, balanced, deep, review

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fast: "Fast"
        case .balanced: "Balanced"
        case .deep: "Deep"
        case .review: "Review"
        }
    }

    public var defaultMoveTimeMilliseconds: Int {
        switch self {
        case .fast: 400
        case .balanced: 1500
        case .deep: 6000
        case .review: 800
        }
    }

    public var defaultMultiPV: Int {
        switch self {
        case .fast: 1
        case .balanced: 3
        case .deep: 5
        case .review: 2
        }
    }
}

public struct SearchRequest: Sendable, Hashable {
    public var stateID: UInt64
    public var position: ChessPosition
    /// Moves leading from `position` (used for repetition awareness). Usually empty.
    public var moves: [Move]
    public var profile: AnalysisProfile
    public var moveTimeMilliseconds: Int?
    public var depth: Int?
    public var nodes: Int?
    public var multiPV: Int

    public init(stateID: UInt64, position: ChessPosition, moves: [Move] = [], profile: AnalysisProfile,
                moveTimeMilliseconds: Int? = nil, depth: Int? = nil, nodes: Int? = nil, multiPV: Int? = nil) {
        self.stateID = stateID
        self.position = position
        self.moves = moves
        self.profile = profile
        self.moveTimeMilliseconds = moveTimeMilliseconds
        self.depth = depth
        self.nodes = nodes
        self.multiPV = max(1, multiPV ?? profile.defaultMultiPV)
        if moveTimeMilliseconds == nil && depth == nil && nodes == nil {
            self.moveTimeMilliseconds = profile.defaultMoveTimeMilliseconds
        }
    }

    var goCommand: String {
        var parts = ["go"]
        if let d = depth { parts += ["depth", String(d)] }
        if let n = nodes { parts += ["nodes", String(n)] }
        if let t = moveTimeMilliseconds { parts += ["movetime", String(t)] }
        return parts.joined(separator: " ")
    }

    var positionCommand: String {
        var cmd = "position fen \(position.fen)"
        if !moves.isEmpty { cmd += " moves " + moves.map(\.uci).joined(separator: " ") }
        return cmd
    }
}
