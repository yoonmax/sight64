import Foundation

/// The 13 per-square classes, in ChessQueries' class order.
public enum SquareClass: Int, Sendable, CaseIterable, Codable {
    case empty = 0
    case whitePawn, whiteKnight, whiteBishop, whiteRook, whiteQueen, whiteKing
    case blackPawn, blackKnight, blackBishop, blackRook, blackQueen, blackKing

    public var piece: Piece? {
        switch self {
        case .empty: nil
        case .whitePawn: Piece(.white, .pawn)
        case .whiteKnight: Piece(.white, .knight)
        case .whiteBishop: Piece(.white, .bishop)
        case .whiteRook: Piece(.white, .rook)
        case .whiteQueen: Piece(.white, .queen)
        case .whiteKing: Piece(.white, .king)
        case .blackPawn: Piece(.black, .pawn)
        case .blackKnight: Piece(.black, .knight)
        case .blackBishop: Piece(.black, .bishop)
        case .blackRook: Piece(.black, .rook)
        case .blackQueen: Piece(.black, .queen)
        case .blackKing: Piece(.black, .king)
        }
    }

    public init(piece: Piece?) {
        guard let piece else { self = .empty; return }
        let base = piece.color == .white ? 0 : 6
        self = SquareClass(rawValue: base + Int(piece.kind.rawValue))!
    }

    public var symbol: Character { piece?.fenCharacter ?? "." }
}

/// Per-square class probabilities for one frame, indexed by chess square
/// (a1 = 0). Recognisers that only see occupancy fill `occupancy` instead.
public struct BoardObservation: Sendable {
    /// 64 × 13 probabilities, row-major by `Square.index`. Nil for
    /// occupancy-only observations.
    public var probabilities: [Float]?
    /// Probability that each square is occupied (always present).
    public var occupancy: [Float]
    /// Optional probability that an occupied square holds a white piece.
    public var whiteGivenOccupied: [Float]?
    public var source: String
    public var latencyMilliseconds: Double
    /// e1→e8 viewing direction (cos, sin) in the input image, when the model predicts it.
    public var viewingDirection: (cos: Float, sin: Float)?
    public var timestamp: TimeInterval

    public init(probabilities: [Float]?, occupancy: [Float], whiteGivenOccupied: [Float]? = nil,
                source: String, latencyMilliseconds: Double, viewingDirection: (cos: Float, sin: Float)? = nil,
                timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.probabilities = probabilities
        self.occupancy = occupancy
        self.whiteGivenOccupied = whiteGivenOccupied
        self.source = source
        self.latencyMilliseconds = latencyMilliseconds
        self.viewingDirection = viewingDirection
        self.timestamp = timestamp
    }

    /// Builds an observation from model logits in ChessQueries' canonical
    /// order (a8, b8, ..., h8, a7, ..., h1) with 13 classes per square.
    public static func fromCanonicalLogits(_ logits: [Float], source: String, latencyMilliseconds: Double,
                                           viewingDirection: (cos: Float, sin: Float)? = nil) -> BoardObservation {
        precondition(logits.count == 64 * 13)
        var probs = [Float](repeating: 0, count: 64 * 13)
        var occupancy = [Float](repeating: 0, count: 64)
        for k in 0..<64 {
            let square = Square(file: k % 8, rank: 7 - k / 8)
            let row = Array(logits[(k * 13)..<(k * 13 + 13)])
            let m = row.max() ?? 0
            let exps = row.map { exp($0 - m) }
            let z = exps.reduce(0, +)
            for c in 0..<13 { probs[square.index * 13 + c] = exps[c] / z }
            occupancy[square.index] = 1 - probs[square.index * 13]
        }
        return BoardObservation(probabilities: probs, occupancy: occupancy, source: source,
                                latencyMilliseconds: latencyMilliseconds, viewingDirection: viewingDirection)
    }

    public func probability(of cls: SquareClass, at square: Square) -> Float {
        if let p = probabilities { return p[square.index * 13 + cls.rawValue] }
        let occ = occupancy[square.index]
        if cls == .empty { return 1 - occ }
        // Occupancy-only: spread mass uniformly over the 12 piece classes
        // (or the 6 of the observed colour when colour is known).
        if let white = whiteGivenOccupied?[square.index], let piece = cls.piece {
            return occ * (piece.color == .white ? white : 1 - white) / 6
        }
        return occ / 12
    }

    public func ranked(at square: Square) -> [(SquareClass, Float)] {
        SquareClass.allCases.map { ($0, probability(of: $0, at: square)) }.sorted { $0.1 > $1.1 }
    }

    /// Most likely placement (argmax per square). Only meaningful for
    /// full-class observations.
    public var argmaxPlacement: BoardPlacement {
        var placement = BoardPlacement()
        for s in Square.all { placement[s] = ranked(at: s).first?.0.piece }
        return placement
    }

    public var hasPieceIdentity: Bool { probabilities != nil }

    /// Log-likelihood that this observation shows `placement`.
    public func logLikelihood(of placement: BoardPlacement, floor: Float = 1e-4) -> Double {
        var total = 0.0
        for s in Square.all {
            total += Double(log(max(floor, probability(of: SquareClass(piece: placement[s]), at: s))))
        }
        return total
    }
}

/// Confidence summaries for an observation.
public struct ConfidenceReport: Sendable {
    /// Product of per-square top-1 probabilities — the model's own estimate
    /// that *every* square is right (assumes independence; optimistic).
    public var boardConfidence: Double
    public var weakestSquare: Square?
    public var weakestProbability: Double
    /// Squares whose top class is below the review threshold.
    public var uncertainSquares: [Square]
    public var perSquare: [Double]
}

public enum ConfidenceEvaluator {
    public static func report(for observation: BoardObservation, reviewThreshold: Double = 0.85) -> ConfidenceReport {
        var perSquare = [Double](repeating: 0, count: 64)
        var logSum = 0.0
        var weakest: (Square, Double)?
        var uncertain: [Square] = []
        for s in Square.all {
            let top = Double(observation.ranked(at: s).first?.1 ?? 0)
            let p = observation.hasPieceIdentity ? top : max(Double(observation.occupancy[s.index]), 1 - Double(observation.occupancy[s.index]))
            perSquare[s.index] = p
            logSum += log(max(p, 1e-9))
            if p < (weakest?.1 ?? 2) { weakest = (s, p) }
            if p < reviewThreshold { uncertain.append(s) }
        }
        return ConfidenceReport(boardConfidence: exp(logSum), weakestSquare: weakest?.0,
                                weakestProbability: weakest?.1 ?? 0, uncertainSquares: uncertain, perSquare: perSquare)
    }
}
