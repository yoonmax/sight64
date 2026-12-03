import Foundation

public extension ChessPosition {
    /// Standard Algebraic Notation for a legal move, e.g. "Nf3", "exd5", "O-O", "e8=Q#".
    func san(for move: Move) -> String {
        guard let piece = placement[move.from] else { return move.uci }
        var san: String
        if isCastling(move) {
            san = move.to.file == 6 ? "O-O" : "O-O-O"
        } else if piece.kind == .pawn {
            san = ""
            if isCapture(move) { san += "\(move.from.fileLetter)x" }
            san += move.to.name
            if let promo = move.promotion { san += "=\(promo.letter)" }
        } else {
            san = String(piece.kind.letter)
            // Disambiguation among identical pieces that can reach the same square.
            let rivals = legalMoves().filter {
                $0.to == move.to && $0.from != move.from && placement[$0.from] == piece
            }
            if !rivals.isEmpty {
                let sameFile = rivals.contains { $0.from.file == move.from.file }
                let sameRank = rivals.contains { $0.from.rank == move.from.rank }
                if !sameFile {
                    san.append(move.from.fileLetter)
                } else if !sameRank {
                    san += String(move.from.rank + 1)
                } else {
                    san += move.from.name
                }
            }
            if isCapture(move) { san += "x" }
            san += move.to.name
        }
        let next = applyingUnchecked(move)
        if next.isInCheck {
            san += next.legalMoves().isEmpty ? "#" : "+"
        }
        return san
    }

    /// Parses SAN (tolerating "0-0", missing check marks and annotation glyphs).
    func move(fromSAN raw: String) -> Move? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        while let last = s.last, "+#!?".contains(last) { s.removeLast() }
        s = s.replacingOccurrences(of: "0", with: "O")
        let legal = legalMoves()
        if s == "O-O" || s == "O-O-O" {
            return legal.first { isCastling($0) && ($0.to.file == 6) == (s == "O-O") }
        }
        return legal.first { san(for: $0).trimmingCharacters(in: CharacterSet(charactersIn: "+#")) == s }
    }
}

/// Spoken, human-friendly descriptions of moves ("Knight to f3", "Castle kingside").
public enum MoveSpeech {
    public static func phrase(for move: Move, in position: ChessPosition) -> String {
        guard let piece = position[move.from] else { return move.uci }
        if position.isCastling(move) {
            return move.to.file == 6 ? "Castle kingside" : "Castle queenside"
        }
        let next = position.applyingUnchecked(move)
        let mate = next.isInCheck && next.legalMoves().isEmpty
        let check = next.isInCheck && !mate
        let name = piece.kind.name.capitalized
        var phrase: String
        if position.isCapture(move) {
            if piece.kind == .pawn {
                phrase = "Pawn \(spoken(move.from.fileLetter)) takes \(spoken(move.to))"
            } else {
                phrase = "\(name) takes \(spoken(move.to))"
            }
        } else {
            phrase = "\(name) to \(spoken(move.to))"
        }
        if position.isEnPassant(move) { phrase += ", en passant" }
        if let promo = move.promotion { phrase += ", promoting to \(promo.name)" }
        if mate { phrase += ", checkmate" } else if check { phrase += ", check" }
        return phrase
    }

    /// Spells squares so speech synthesizers don't read "a4" as a paper size.
    static func spoken(_ square: Square) -> String {
        "\(spoken(square.fileLetter)) \(square.rank + 1)"
    }

    static func spoken(_ file: Character) -> String {
        file == "a" ? "A" : String(file)
    }
}
