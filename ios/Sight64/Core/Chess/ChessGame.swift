import Foundation

/// How a move entered the game record.
public enum MoveSource: String, Sendable, Codable, Hashable {
    case vision        // confirmed by the camera tracker
    case manual        // entered or corrected by the user
    case imported      // from PGN
}

public struct GameMoveRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var move: Move
    public var san: String
    public var positionAfter: ChessPosition
    public var timestamp: Date
    public var source: MoveSource
    /// Recognition confidence (0...1) for camera-confirmed moves.
    public var confidence: Double?
    /// Engine evaluation of the position after the move, from White's perspective.
    public var evaluation: EngineScore?

    public init(move: Move, san: String, positionAfter: ChessPosition, timestamp: Date = Date(),
                source: MoveSource, confidence: Double? = nil, evaluation: EngineScore? = nil) {
        self.id = UUID()
        self.move = move
        self.san = san
        self.positionAfter = positionAfter
        self.timestamp = timestamp
        self.source = source
        self.confidence = confidence
        self.evaluation = evaluation
    }
}

public enum GameOutcome: Sendable, Equatable, Codable {
    case ongoing
    case checkmate(winner: PieceColor)
    case stalemate
    case insufficientMaterial
    case fiftyMoveRule
    case threefoldRepetition

    public var pgnResult: String {
        switch self {
        case .ongoing: "*"
        case .checkmate(let w): w == .white ? "1-0" : "0-1"
        default: "1/2-1/2"
        }
    }

    public var summary: String {
        switch self {
        case .ongoing: "In progress"
        case .checkmate(let w): "Checkmate — \(w.name) wins"
        case .stalemate: "Stalemate"
        case .insufficientMaterial: "Draw — insufficient material"
        case .fiftyMoveRule: "Draw — fifty-move rule"
        case .threefoldRepetition: "Draw — threefold repetition"
        }
    }
}

/// A game history built only from legal moves.
public struct ChessGame: Sendable, Codable, Hashable {
    public private(set) var initialPosition: ChessPosition
    public private(set) var moves: [GameMoveRecord] = []
    public var headers: [String: String]

    public init(initialPosition: ChessPosition = .standard, headers: [String: String] = [:]) {
        self.initialPosition = initialPosition
        self.headers = headers
    }

    public var currentPosition: ChessPosition { moves.last?.positionAfter ?? initialPosition }

    /// Every position from the initial one through the current one.
    public var positions: [ChessPosition] { [initialPosition] + moves.map(\.positionAfter) }

    @discardableResult
    public mutating func play(_ move: Move, source: MoveSource, confidence: Double? = nil,
                              timestamp: Date = Date()) throws -> GameMoveRecord {
        let before = currentPosition
        let san = before.san(for: move)
        let after = try before.applying(move)
        let record = GameMoveRecord(move: move, san: san, positionAfter: after, timestamp: timestamp,
                                    source: source, confidence: confidence)
        moves.append(record)
        return record
    }

    @discardableResult
    public mutating func undo() -> GameMoveRecord? { moves.popLast() }

    /// Drops every move after `ply` (0 = back to the initial position).
    public mutating func truncate(toPly ply: Int) {
        guard ply >= 0, ply < moves.count else { return }
        moves.removeSubrange(ply...)
    }

    public mutating func setEvaluation(_ score: EngineScore?, forPly ply: Int) {
        guard moves.indices.contains(ply - 1) else { return }
        moves[ply - 1].evaluation = score
    }

    public func repetitionCount(of position: ChessPosition) -> Int {
        positions.filter { $0.repetitionKey == position.repetitionKey }.count
    }

    public var outcome: GameOutcome {
        let p = currentPosition
        if p.legalMoves().isEmpty {
            return p.isInCheck ? .checkmate(winner: p.sideToMove.opposite) : .stalemate
        }
        if p.hasInsufficientMaterial { return .insufficientMaterial }
        if p.isFiftyMoveDraw { return .fiftyMoveRule }
        if repetitionCount(of: p) >= 3 { return .threefoldRepetition }
        return .ongoing
    }
}
