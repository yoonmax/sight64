import Foundation

/// A complete chess position: placement plus every FEN state field that a
/// photograph alone cannot reveal.
public struct ChessPosition: Sendable, Hashable, Codable, CustomStringConvertible {
    public var placement: BoardPlacement
    public var sideToMove: PieceColor
    public var castling: CastlingRights
    /// Square a pawn skipped over on the previous move, if any.
    public var enPassant: Square?
    public var halfmoveClock: Int
    public var fullmoveNumber: Int

    public init(
        placement: BoardPlacement,
        sideToMove: PieceColor,
        castling: CastlingRights,
        enPassant: Square? = nil,
        halfmoveClock: Int = 0,
        fullmoveNumber: Int = 1
    ) {
        self.placement = placement
        self.sideToMove = sideToMove
        self.castling = castling
        self.enPassant = enPassant
        self.halfmoveClock = halfmoveClock
        self.fullmoveNumber = fullmoveNumber
    }

    public static let standard = ChessPosition(
        placement: .standardStart, sideToMove: .white, castling: .all)

    public static let standardFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    // MARK: FEN

    public init(fen: String) throws(FENError) {
        let fields = fen.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard fields.count == 6 || fields.count == 4 else { throw .wrongFieldCount(fields.count) }
        let placement = try BoardPlacement(fen: fields[0])
        let side: PieceColor
        switch fields[1] {
        case "w": side = .white
        case "b": side = .black
        default: throw .invalidSideToMove(fields[1])
        }
        var castling: CastlingRights = []
        if fields[2] != "-" {
            for ch in fields[2] {
                switch ch {
                case "K": castling.insert(.whiteKingside)
                case "Q": castling.insert(.whiteQueenside)
                case "k": castling.insert(.blackKingside)
                case "q": castling.insert(.blackQueenside)
                default: throw .invalidCastling(fields[2])
                }
            }
        }
        var ep: Square?
        if fields[3] != "-" {
            guard let sq = Square(fields[3]), sq.rank == (side == .white ? 5 : 2) else {
                throw .invalidEnPassant(fields[3])
            }
            ep = sq
        }
        var half = 0, full = 1
        if fields.count == 6 {
            guard let h = Int(fields[4]), h >= 0 else { throw .invalidClock(fields[4]) }
            guard let f = Int(fields[5]), f >= 1 else { throw .invalidClock(fields[5]) }
            half = h
            full = f
        }
        self.init(placement: placement, sideToMove: side, castling: castling,
                  enPassant: ep, halfmoveClock: half, fullmoveNumber: full)
    }

    /// Full FEN. The en passant square is written only when an en passant
    /// capture is actually legal, matching Stockfish and python-chess.
    public var fen: String {
        let ep = legalEnPassantSquare?.name ?? "-"
        let side = sideToMove == .white ? "w" : "b"
        return "\(placement.fen) \(side) \(castling.fen) \(ep) \(halfmoveClock) \(fullmoveNumber)"
    }

    public var description: String { fen }

    /// Identity used for threefold repetition (ignores move counters).
    public var repetitionKey: String {
        "\(placement.fen) \(sideToMove == .white ? "w" : "b") \(castling.fen) \(legalEnPassantSquare?.name ?? "-")"
    }

    public subscript(square: Square) -> Piece? {
        get { placement[square] }
        set { placement[square] = newValue }
    }

    // MARK: Attacks

    static let knightOffsets = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    static let kingOffsets = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    static let rookDirections = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    static let bishopDirections = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    /// True if any piece of `color` attacks `square`.
    public func isAttacked(_ square: Square, by color: PieceColor) -> Bool {
        let pawnRankStep = color == .white ? -1 : 1
        for df in [-1, 1] {
            if let s = square.offset(file: df, rank: pawnRankStep), placement[s] == Piece(color, .pawn) {
                return true
            }
        }
        for (df, dr) in Self.knightOffsets {
            if let s = square.offset(file: df, rank: dr), placement[s] == Piece(color, .knight) { return true }
        }
        for (df, dr) in Self.kingOffsets {
            if let s = square.offset(file: df, rank: dr), placement[s] == Piece(color, .king) { return true }
        }
        for (dirs, kinds) in [(Self.rookDirections, [PieceKind.rook, .queen]),
                              (Self.bishopDirections, [PieceKind.bishop, .queen])] {
            for (df, dr) in dirs {
                var current = square.offset(file: df, rank: dr)
                while let s = current {
                    if let p = placement[s] {
                        if p.color == color && kinds.contains(p.kind) { return true }
                        break
                    }
                    current = s.offset(file: df, rank: dr)
                }
            }
        }
        return false
    }

    public func kingSquare(_ color: PieceColor) -> Square? {
        placement.squares(of: Piece(color, .king)).first
    }

    public var isInCheck: Bool {
        guard let k = kingSquare(sideToMove) else { return false }
        return isAttacked(k, by: sideToMove.opposite)
    }

    // MARK: Move generation

    public func pseudoLegalMoves() -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(48)
        let us = sideToMove
        for from in Square.all {
            guard let piece = placement[from], piece.color == us else { continue }
            switch piece.kind {
            case .pawn: appendPawnMoves(from: from, into: &moves)
            case .knight: appendStepMoves(from: from, offsets: Self.knightOffsets, into: &moves)
            case .king:
                appendStepMoves(from: from, offsets: Self.kingOffsets, into: &moves)
                appendCastling(from: from, into: &moves)
            case .bishop: appendSlides(from: from, directions: Self.bishopDirections, into: &moves)
            case .rook: appendSlides(from: from, directions: Self.rookDirections, into: &moves)
            case .queen: appendSlides(from: from, directions: Self.rookDirections + Self.bishopDirections, into: &moves)
            }
        }
        return moves
    }

    public func legalMoves() -> [Move] {
        pseudoLegalMoves().filter { move in
            let next = applyingUnchecked(move)
            guard let k = next.kingSquare(sideToMove) else { return true }
            return !next.isAttacked(k, by: sideToMove.opposite)
        }
    }

    public func isLegal(_ move: Move) -> Bool { legalMoves().contains(move) }

    private func appendPawnMoves(from: Square, into moves: inout [Move]) {
        let us = sideToMove
        let dir = us == .white ? 1 : -1
        let startRank = us == .white ? 1 : 6
        let lastRank = us == .white ? 7 : 0
        func add(_ to: Square) {
            if to.rank == lastRank {
                for p in PieceKind.promotionChoices { moves.append(Move(from: from, to: to, promotion: p)) }
            } else {
                moves.append(Move(from: from, to: to))
            }
        }
        if let one = from.offset(file: 0, rank: dir), placement[one] == nil {
            add(one)
            if from.rank == startRank, let two = from.offset(file: 0, rank: 2 * dir), placement[two] == nil {
                moves.append(Move(from: from, to: two))
            }
        }
        for df in [-1, 1] {
            guard let to = from.offset(file: df, rank: dir) else { continue }
            if let target = placement[to], target.color != us {
                add(to)
            } else if to == enPassant, placement[to] == nil {
                moves.append(Move(from: from, to: to))
            }
        }
    }

    private func appendStepMoves(from: Square, offsets: [(Int, Int)], into moves: inout [Move]) {
        for (df, dr) in offsets {
            guard let to = from.offset(file: df, rank: dr) else { continue }
            if let target = placement[to], target.color == sideToMove { continue }
            moves.append(Move(from: from, to: to))
        }
    }

    private func appendSlides(from: Square, directions: [(Int, Int)], into moves: inout [Move]) {
        for (df, dr) in directions {
            var current = from.offset(file: df, rank: dr)
            while let to = current {
                if let target = placement[to] {
                    if target.color != sideToMove { moves.append(Move(from: from, to: to)) }
                    break
                }
                moves.append(Move(from: from, to: to))
                current = to.offset(file: df, rank: dr)
            }
        }
    }

    private func appendCastling(from: Square, into moves: inout [Move]) {
        let us = sideToMove
        let backRank = us == .white ? 0 : 7
        guard from == Square(file: 4, rank: backRank) else { return }
        let them = us.opposite
        let kingside: CastlingRights = us == .white ? .whiteKingside : .blackKingside
        let queenside: CastlingRights = us == .white ? .whiteQueenside : .blackQueenside
        func sq(_ f: Int) -> Square { Square(file: f, rank: backRank) }
        let rook = Piece(us, .rook)
        if castling.contains(kingside), placement[sq(7)] == rook,
           placement[sq(5)] == nil, placement[sq(6)] == nil,
           !isAttacked(sq(4), by: them), !isAttacked(sq(5), by: them), !isAttacked(sq(6), by: them) {
            moves.append(Move(from: from, to: sq(6)))
        }
        if castling.contains(queenside), placement[sq(0)] == rook,
           placement[sq(1)] == nil, placement[sq(2)] == nil, placement[sq(3)] == nil,
           !isAttacked(sq(4), by: them), !isAttacked(sq(3), by: them), !isAttacked(sq(2), by: them) {
            moves.append(Move(from: from, to: sq(2)))
        }
    }

    // MARK: Making moves

    public enum MoveError: Error, Equatable, Sendable {
        case illegalMove(String)
    }

    /// Applies a legal move. Throws if `move` is not legal in this position.
    public func applying(_ move: Move) throws(MoveError) -> ChessPosition {
        guard isLegal(move) else { throw .illegalMove(move.uci) }
        return applyingUnchecked(move)
    }

    public func isCastling(_ move: Move) -> Bool {
        placement[move.from]?.kind == .king && abs(move.to.file - move.from.file) == 2
    }

    public func isEnPassant(_ move: Move) -> Bool {
        placement[move.from]?.kind == .pawn && move.from.file != move.to.file
            && placement[move.to] == nil && move.to == enPassant
    }

    public func isCapture(_ move: Move) -> Bool {
        placement[move.to] != nil || isEnPassant(move)
    }

    /// Applies a pseudo-legal move without checking king safety.
    func applyingUnchecked(_ move: Move) -> ChessPosition {
        var next = self
        guard let piece = placement[move.from] else { return next }
        let captured = placement[move.to]
        let us = sideToMove

        if isEnPassant(move) {
            next.placement[Square(file: move.to.file, rank: move.from.rank)] = nil
        }
        if isCastling(move) {
            let rank = move.from.rank
            let kingside = move.to.file == 6
            let rookFrom = Square(file: kingside ? 7 : 0, rank: rank)
            let rookTo = Square(file: kingside ? 5 : 3, rank: rank)
            next.placement[rookTo] = next.placement[rookFrom]
            next.placement[rookFrom] = nil
        }
        next.placement[move.from] = nil
        next.placement[move.to] = move.promotion.map { Piece(us, $0) } ?? piece

        // Castling rights
        if piece.kind == .king {
            next.castling.subtract(us == .white ? [.whiteKingside, .whiteQueenside] : [.blackKingside, .blackQueenside])
        }
        for s in [move.from, move.to] {
            switch s.index {
            case 0: next.castling.remove(.whiteQueenside)
            case 7: next.castling.remove(.whiteKingside)
            case 56: next.castling.remove(.blackQueenside)
            case 63: next.castling.remove(.blackKingside)
            default: break
            }
        }

        next.enPassant = nil
        if piece.kind == .pawn && abs(move.to.rank - move.from.rank) == 2 {
            next.enPassant = Square(file: move.from.file, rank: (move.from.rank + move.to.rank) / 2)
        }
        next.halfmoveClock = (piece.kind == .pawn || captured != nil) ? 0 : halfmoveClock + 1
        if us == .black { next.fullmoveNumber += 1 }
        next.sideToMove = us.opposite
        return next
    }

    /// The en passant square only if a legal en passant capture exists.
    public var legalEnPassantSquare: Square? {
        guard let ep = enPassant else { return nil }
        let dir = sideToMove == .white ? -1 : 1
        for df in [-1, 1] {
            guard let from = ep.offset(file: df, rank: dir),
                  placement[from] == Piece(sideToMove, .pawn) else { continue }
            let move = Move(from: from, to: ep)
            let next = applyingUnchecked(move)
            if let k = next.kingSquare(sideToMove), !next.isAttacked(k, by: sideToMove.opposite) {
                return ep
            }
        }
        return nil
    }

    // MARK: Game status

    public var isCheckmate: Bool { isInCheck && legalMoves().isEmpty }
    public var isStalemate: Bool { !isInCheck && legalMoves().isEmpty }

    /// Dead positions recognised by FIDE's common cases: K v K, K+minor v K,
    /// and K+B v K+B with bishops on the same colour.
    public var hasInsufficientMaterial: Bool {
        var minors: [(Piece, Square)] = []
        for s in Square.all {
            guard let p = placement[s], p.kind != .king else { continue }
            switch p.kind {
            case .pawn, .rook, .queen: return false
            default: minors.append((p, s))
            }
        }
        if minors.count <= 1 { return true }
        if minors.allSatisfy({ $0.0.kind == .bishop }) {
            let colors = Set(minors.map { $0.1.isLight })
            return colors.count == 1
        }
        return false
    }

    public var isFiftyMoveDraw: Bool { halfmoveClock >= 100 }

    // MARK: Perft

    /// Counts leaf nodes of the legal move tree; used to verify move generation.
    public func perft(_ depth: Int) -> Int {
        if depth == 0 { return 1 }
        let moves = legalMoves()
        if depth == 1 { return moves.count }
        return moves.reduce(0) { $0 + applyingUnchecked($1).perft(depth - 1) }
    }
}
