import Foundation

public enum PGNManager {
    public static func export(_ game: ChessGame, includeEvaluations: Bool = true) -> String {
        var headers = game.headers
        let today = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
            .replacingOccurrences(of: "-", with: ".")
        let defaults = ["Event": "sight64 session", "Site": "?", "Date": today,
                        "Round": "-", "White": "?", "Black": "?"]
        for (key, value) in defaults where headers[key] == nil { headers[key] = value }
        headers["Result"] = game.outcome.pgnResult
        if game.initialPosition.fen != ChessPosition.standardFEN {
            headers["SetUp"] = "1"
            headers["FEN"] = game.initialPosition.fen
        }

        let sevenTagOrder = ["Event", "Site", "Date", "Round", "White", "Black", "Result"]
        var lines = sevenTagOrder.compactMap { key in headers[key].map { "[\(key) \"\(escape($0))\"]" } }
        for key in headers.keys.sorted() where !sevenTagOrder.contains(key) {
            lines.append("[\(key) \"\(escape(headers[key]!))\"]")
        }
        lines.append("")

        var tokens: [String] = []
        var position = game.initialPosition
        for (index, record) in game.moves.enumerated() {
            if position.sideToMove == .white {
                tokens.append("\(position.fullmoveNumber).")
            } else if index == 0 {
                tokens.append("\(position.fullmoveNumber)...")
            }
            tokens.append(record.san)
            if includeEvaluations, let eval = record.evaluation {
                tokens.append("{[%eval \(eval.pgnEvalString)]}")
            }
            position = record.positionAfter
        }
        tokens.append(game.outcome.pgnResult)

        // Wrap movetext at 79 columns as the PGN standard recommends.
        var movetext: [String] = []
        var current = ""
        for token in tokens {
            if current.isEmpty {
                current = token
            } else if current.count + 1 + token.count > 79 {
                movetext.append(current)
                current = token
            } else {
                current += " " + token
            }
        }
        if !current.isEmpty { movetext.append(current) }
        return (lines + movetext).joined(separator: "\n") + "\n"
    }

    public enum ImportError: Error, LocalizedError, Equatable {
        case illegalMove(String, ply: Int)
        case badSetup(String)
        public var errorDescription: String? {
            switch self {
            case .illegalMove(let san, let ply): "Move \(san) at ply \(ply) is not legal."
            case .badSetup(let fen): "Invalid FEN header: \(fen)"
            }
        }
    }

    /// Imports the main line of a single-game PGN (comments and variations are skipped).
    public static func importGame(_ pgn: String) throws -> ChessGame {
        var headers: [String: String] = [:]
        var movetext = ""
        for line in pgn.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"),
               let space = trimmed.firstIndex(of: " ") {
                let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<space])
                var value = String(trimmed[trimmed.index(after: space)..<trimmed.index(before: trimmed.endIndex)])
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                headers[key] = value
            } else {
                movetext += trimmed + " "
            }
        }
        var start = ChessPosition.standard
        if let fen = headers["FEN"] {
            guard let p = try? ChessPosition(fen: fen) else { throw ImportError.badSetup(fen) }
            start = p
        }
        var game = ChessGame(initialPosition: start, headers: headers)

        // Strip comments and variations.
        var cleaned = ""
        var braceDepth = 0, parenDepth = 0
        for ch in movetext {
            switch ch {
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            case "(" where braceDepth == 0: parenDepth += 1
            case ")" where braceDepth == 0: parenDepth = max(0, parenDepth - 1)
            default: if braceDepth == 0 && parenDepth == 0 { cleaned.append(ch) }
            }
        }
        let results: Set<String> = ["1-0", "0-1", "1/2-1/2", "*"]
        for raw in cleaned.split(whereSeparator: \.isWhitespace).map(String.init) {
            var token = raw
            if results.contains(token) || token.hasPrefix("$") { continue }
            if let dot = token.lastIndex(of: ".") { token = String(token[token.index(after: dot)...]) }
            if token.isEmpty { continue }
            guard let move = game.currentPosition.move(fromSAN: token) else {
                throw ImportError.illegalMove(token, ply: game.moves.count + 1)
            }
            try game.play(move, source: .imported)
        }
        return game
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
