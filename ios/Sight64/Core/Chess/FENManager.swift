import Foundation

/// A problem that makes a position unsafe to send to the engine.
public enum PositionIssue: Equatable, Sendable, CustomStringConvertible {
    case missingKing(PieceColor)
    case tooManyKings(PieceColor)
    case pawnOnBackRank(Square)
    case tooManyPieces(PieceColor, Int)
    case tooManyPawns(PieceColor, Int)
    case opponentInCheck
    case castlingRightsInconsistent(String)
    case enPassantInconsistent
    case kingsAdjacent

    public var description: String {
        switch self {
        case .missingKing(let c): "\(c.name) has no king."
        case .tooManyKings(let c): "\(c.name) has more than one king."
        case .pawnOnBackRank(let s): "A pawn can't stand on \(s.name)."
        case .tooManyPieces(let c, let n): "\(c.name) has \(n) pieces (max 16)."
        case .tooManyPawns(let c, let n): "\(c.name) has \(n) pawns (max 8)."
        case .opponentInCheck: "The side that just moved is still in check."
        case .castlingRightsInconsistent(let r): "Castling right \(r) doesn't match king and rook positions."
        case .enPassantInconsistent: "The en passant square doesn't match a pawn that just moved two squares."
        case .kingsAdjacent: "The kings are touching."
        }
    }
}

public enum FENManager {
    /// Every rule violation that would make the position illegal or unsafe for
    /// engine analysis. An empty result means the position is valid.
    public static func issues(in position: ChessPosition) -> [PositionIssue] {
        var issues: [PositionIssue] = []
        let p = position.placement
        for color in PieceColor.allCases {
            let kings = p.squares(of: Piece(color, .king)).count
            if kings == 0 { issues.append(.missingKing(color)) }
            if kings > 1 { issues.append(.tooManyKings(color)) }
            let pieces = Square.all.filter { p[$0]?.color == color }.count
            if pieces > 16 { issues.append(.tooManyPieces(color, pieces)) }
            let pawns = p.squares(of: Piece(color, .pawn)).count
            if pawns > 8 { issues.append(.tooManyPawns(color, pawns)) }
        }
        for s in Square.all where (s.rank == 0 || s.rank == 7) && p[s]?.kind == .pawn {
            issues.append(.pawnOnBackRank(s))
        }
        if let wk = position.kingSquare(.white), let bk = position.kingSquare(.black),
           abs(wk.file - bk.file) <= 1 && abs(wk.rank - bk.rank) <= 1 {
            issues.append(.kingsAdjacent)
        }
        if let k = position.kingSquare(position.sideToMove.opposite),
           position.isAttacked(k, by: position.sideToMove) {
            issues.append(.opponentInCheck)
        }
        let rights: [(CastlingRights, String, PieceColor, Int)] = [
            (.whiteKingside, "K", .white, 7), (.whiteQueenside, "Q", .white, 0),
            (.blackKingside, "k", .black, 63), (.blackQueenside, "q", .black, 56),
        ]
        for (right, name, color, rookIndex) in rights where position.castling.contains(right) {
            let kingHome = Square(color == .white ? 4 : 60)
            if p[kingHome] != Piece(color, .king) || p[Square(rookIndex)] != Piece(color, .rook) {
                issues.append(.castlingRightsInconsistent(name))
            }
        }
        if let ep = position.enPassant {
            let mover = position.sideToMove.opposite
            let pawnSquare = Square(file: ep.file, rank: mover == .white ? 3 : 4)
            let origin = Square(file: ep.file, rank: mover == .white ? 1 : 6)
            if p[pawnSquare] != Piece(mover, .pawn) || p[ep] != nil || p[origin] != nil {
                issues.append(.enPassantInconsistent)
            }
        }
        return issues
    }

    /// Parses and validates a FEN for engine use.
    public static func validatedPosition(fen: String) throws -> ChessPosition {
        let position = try ChessPosition(fen: fen)
        let problems = issues(in: position)
        guard problems.isEmpty else { throw ValidationError(issues: problems) }
        return position
    }

    public struct ValidationError: Error, LocalizedError, Sendable {
        public let issues: [PositionIssue]
        public var errorDescription: String? { issues.map(\.description).joined(separator: " ") }
    }

    /// Castling rights that are *possible* given the placement (king and rook
    /// on their home squares). The user must still confirm them for a midgame
    /// photo — a camera can't see whether the king has moved before.
    public static func plausibleCastlingRights(for placement: BoardPlacement) -> CastlingRights {
        var rights: CastlingRights = []
        if placement[Square(4)] == Piece(.white, .king) {
            if placement[Square(7)] == Piece(.white, .rook) { rights.insert(.whiteKingside) }
            if placement[Square(0)] == Piece(.white, .rook) { rights.insert(.whiteQueenside) }
        }
        if placement[Square(60)] == Piece(.black, .king) {
            if placement[Square(63)] == Piece(.black, .rook) { rights.insert(.blackKingside) }
            if placement[Square(56)] == Piece(.black, .rook) { rights.insert(.blackQueenside) }
        }
        return rights
    }
}
