import Foundation

public enum PieceColor: UInt8, Sendable, Hashable, Codable, CaseIterable {
    case white = 0
    case black = 1

    public var opposite: PieceColor { self == .white ? .black : .white }
    public var name: String { self == .white ? "White" : "Black" }
}

public enum PieceKind: UInt8, Sendable, Hashable, Codable, CaseIterable {
    case pawn = 1, knight, bishop, rook, queen, king

    /// Uppercase SAN / FEN letter ("" for pawns in SAN).
    public var letter: Character {
        switch self {
        case .pawn: "P"
        case .knight: "N"
        case .bishop: "B"
        case .rook: "R"
        case .queen: "Q"
        case .king: "K"
        }
    }

    public var name: String {
        switch self {
        case .pawn: "pawn"
        case .knight: "knight"
        case .bishop: "bishop"
        case .rook: "rook"
        case .queen: "queen"
        case .king: "king"
        }
    }

    public init?(letter: Character) {
        switch letter.uppercased() {
        case "P": self = .pawn
        case "N": self = .knight
        case "B": self = .bishop
        case "R": self = .rook
        case "Q": self = .queen
        case "K": self = .king
        default: return nil
        }
    }

    public static let promotionChoices: [PieceKind] = [.queen, .rook, .bishop, .knight]
}

public struct Piece: Sendable, Hashable, Codable, CustomStringConvertible {
    public var color: PieceColor
    public var kind: PieceKind

    public init(_ color: PieceColor, _ kind: PieceKind) {
        self.color = color
        self.kind = kind
    }

    /// FEN character: uppercase for White, lowercase for Black.
    public var fenCharacter: Character {
        color == .white ? kind.letter : Character(kind.letter.lowercased())
    }

    public init?(fenCharacter: Character) {
        guard let kind = PieceKind(letter: fenCharacter) else { return nil }
        self.init(fenCharacter.isUppercase ? .white : .black, kind)
    }

    /// Compact code used by the board storage: 0 = empty, 1...6 white, 9...14 black.
    var code: UInt8 { kind.rawValue | (color == .black ? 8 : 0) }

    init?(code: UInt8) {
        guard code != 0, let kind = PieceKind(rawValue: code & 7) else { return nil }
        self.init(code & 8 == 0 ? .white : .black, kind)
    }

    public var description: String { String(fenCharacter) }

    public var name: String { "\(color.name.lowercased()) \(kind.name)" }
}

/// A board square, 0 = a1 ... 63 = h8.
public struct Square: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let index: Int

    public init(_ index: Int) {
        precondition((0..<64).contains(index), "square index out of range")
        self.index = index
    }

    public init(file: Int, rank: Int) {
        self.init(rank * 8 + file)
    }

    public init?(_ name: String) {
        let chars = Array(name.lowercased())
        guard chars.count == 2,
              let f = chars[0].asciiValue, let r = chars[1].asciiValue,
              (97...104).contains(f), (49...56).contains(r) else { return nil }
        self.init(file: Int(f) - 97, rank: Int(r) - 49)
    }

    /// 0 = a ... 7 = h
    public var file: Int { index & 7 }
    /// 0 = rank 1 ... 7 = rank 8
    public var rank: Int { index >> 3 }

    public var fileLetter: Character { Character(UnicodeScalar(UInt8(97 + file))) }
    public var name: String { "\(fileLetter)\(rank + 1)" }
    public var description: String { name }

    /// a1 is a dark square.
    public var isLight: Bool { (file + rank) % 2 == 1 }

    public func offset(file df: Int, rank dr: Int) -> Square? {
        let f = file + df, r = rank + dr
        guard (0..<8).contains(f), (0..<8).contains(r) else { return nil }
        return Square(file: f, rank: r)
    }

    public static func < (lhs: Square, rhs: Square) -> Bool { lhs.index < rhs.index }

    public static let all: [Square] = (0..<64).map(Square.init)
}

public struct CastlingRights: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let whiteKingside = CastlingRights(rawValue: 1)
    public static let whiteQueenside = CastlingRights(rawValue: 2)
    public static let blackKingside = CastlingRights(rawValue: 4)
    public static let blackQueenside = CastlingRights(rawValue: 8)
    public static let all: CastlingRights = [.whiteKingside, .whiteQueenside, .blackKingside, .blackQueenside]

    public var fen: String {
        var s = ""
        if contains(.whiteKingside) { s += "K" }
        if contains(.whiteQueenside) { s += "Q" }
        if contains(.blackKingside) { s += "k" }
        if contains(.blackQueenside) { s += "q" }
        return s.isEmpty ? "-" : s
    }
}

public struct Move: Sendable, Hashable, Codable, CustomStringConvertible {
    public var from: Square
    public var to: Square
    public var promotion: PieceKind?

    public init(from: Square, to: Square, promotion: PieceKind? = nil) {
        self.from = from
        self.to = to
        self.promotion = promotion
    }

    /// Long algebraic UCI notation, e.g. "e2e4", "e7e8q".
    public var uci: String {
        from.name + to.name + (promotion.map { String($0.letter).lowercased() } ?? "")
    }

    public init?(uci: String) {
        let s = uci.trimmingCharacters(in: .whitespaces)
        guard s.count == 4 || s.count == 5,
              let from = Square(String(s.prefix(2))),
              let to = Square(String(s.dropFirst(2).prefix(2))) else { return nil }
        var promotion: PieceKind?
        if s.count == 5 {
            guard let p = PieceKind(letter: s.last!), p != .pawn, p != .king else { return nil }
            promotion = p
        }
        self.init(from: from, to: to, promotion: promotion)
    }

    public var description: String { uci }
}
