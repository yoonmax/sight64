import Foundation

/// Piece placement only — what a camera can actually see.
/// Index 0 = a1 ... 63 = h8.
public struct BoardPlacement: Sendable, Hashable, Codable, CustomStringConvertible {
    var codes: [UInt8]

    public init() { codes = Array(repeating: 0, count: 64) }

    init(codes: [UInt8]) {
        precondition(codes.count == 64)
        self.codes = codes
    }

    public subscript(square: Square) -> Piece? {
        get { Piece(code: codes[square.index]) }
        set { codes[square.index] = newValue?.code ?? 0 }
    }

    public subscript(index: Int) -> Piece? {
        get { Piece(code: codes[index]) }
        set { codes[index] = newValue?.code ?? 0 }
    }

    public var occupiedSquares: [Square] { Square.all.filter { codes[$0.index] != 0 } }

    public var pieceCount: Int { codes.reduce(0) { $0 + ($1 == 0 ? 0 : 1) } }

    public func squares(of piece: Piece) -> [Square] {
        Square.all.filter { codes[$0.index] == piece.code }
    }

    /// The first FEN field, e.g. "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR".
    public var fen: String {
        var rows: [String] = []
        for rank in stride(from: 7, through: 0, by: -1) {
            var row = ""
            var empty = 0
            for file in 0..<8 {
                if let piece = self[Square(file: file, rank: rank)] {
                    if empty > 0 { row += String(empty); empty = 0 }
                    row.append(piece.fenCharacter)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { row += String(empty) }
            rows.append(row)
        }
        return rows.joined(separator: "/")
    }

    public init(fen placement: String) throws(FENError) {
        self.init()
        let rows = placement.split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { throw .wrongRankCount(rows.count) }
        for (rowIndex, row) in rows.enumerated() {
            let rank = 7 - rowIndex
            var file = 0
            for ch in row {
                if let n = ch.wholeNumberValue {
                    guard (1...8).contains(n) else { throw .invalidCharacter(ch) }
                    file += n
                } else if let piece = Piece(fenCharacter: ch) {
                    guard file < 8 else { throw .rankTooLong(rank: rank + 1) }
                    self[Square(file: file, rank: rank)] = piece
                    file += 1
                } else {
                    throw .invalidCharacter(ch)
                }
                if file > 8 { throw .rankTooLong(rank: rank + 1) }
            }
            guard file == 8 else { throw .rankTooShort(rank: rank + 1) }
        }
    }

    /// Rotates the placement by 180° (a1 <-> h8). Used when the board is
    /// observed with Black at the bottom.
    public func rotated180() -> BoardPlacement {
        BoardPlacement(codes: codes.reversed())
    }

    /// Squares whose contents differ between two placements.
    public func differences(from other: BoardPlacement) -> [Square] {
        Square.all.filter { codes[$0.index] != other.codes[$0.index] }
    }

    public var description: String {
        var out = ""
        for rank in stride(from: 7, through: 0, by: -1) {
            for file in 0..<8 {
                out.append(self[Square(file: file, rank: rank)]?.fenCharacter ?? ".")
            }
            out.append("\n")
        }
        return out
    }

    public static let standardStart = try! BoardPlacement(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR")
}

public enum FENError: Error, Equatable, Sendable, LocalizedError {
    case wrongFieldCount(Int)
    case wrongRankCount(Int)
    case invalidCharacter(Character)
    case rankTooLong(rank: Int)
    case rankTooShort(rank: Int)
    case invalidSideToMove(String)
    case invalidCastling(String)
    case invalidEnPassant(String)
    case invalidClock(String)

    public var errorDescription: String? {
        switch self {
        case .wrongFieldCount(let n): "FEN must have 6 fields (found \(n))."
        case .wrongRankCount(let n): "FEN placement must have 8 ranks (found \(n))."
        case .invalidCharacter(let c): "Unexpected character '\(c)' in FEN."
        case .rankTooLong(let r): "Rank \(r) has more than 8 squares."
        case .rankTooShort(let r): "Rank \(r) has fewer than 8 squares."
        case .invalidSideToMove(let s): "Side to move must be 'w' or 'b' (found '\(s)')."
        case .invalidCastling(let s): "Invalid castling field '\(s)'."
        case .invalidEnPassant(let s): "Invalid en passant square '\(s)'."
        case .invalidClock(let s): "Invalid move counter '\(s)'."
        }
    }
}
