import Foundation
import Testing
@testable import Sight64Core

@Suite("Chess rules")
struct ChessRulesTests {
    // Reference node counts from the Chess Programming Wiki "Perft Results" page.
    @Test("Perft matches published node counts", arguments: [
        ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 3, 8902),
        ("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 2, 2039),
        ("8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 3, 2812),
        ("r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 3, 9467),
        ("rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 2, 1486),
        ("r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 2, 2079),
    ])
    func perft(fen: String, depth: Int, nodes: Int) throws {
        #expect(try ChessPosition(fen: fen).perft(depth) == nodes)
    }

    @Test func fenRoundTrip() throws {
        let fens = [
            ChessPosition.standardFEN,
            "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
            "8/8/8/8/8/8/8/K6k b - - 37 90",
        ]
        for fen in fens { #expect(try ChessPosition(fen: fen).fen == fen) }
    }

    @Test func fenRejectsMalformedInput() {
        #expect(throws: FENError.self) { try ChessPosition(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP w KQkq - 0 1") }
        #expect(throws: FENError.self) { try ChessPosition(fen: "rnbqkbnr/pppppppp/9/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1") }
        #expect(throws: FENError.self) { try ChessPosition(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR x KQkq - 0 1") }
        #expect(throws: FENError.self) { try ChessPosition(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkz - 0 1") }
        #expect(throws: FENError.self) { try ChessPosition(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq e4 0 1") }
    }

    @Test func validationFindsIllegalPositions() throws {
        let noKing = try ChessPosition(fen: "8/8/8/8/8/8/8/K7 w - - 0 1")
        #expect(FENManager.issues(in: noKing).contains(.missingKing(.black)))
        let pawnBackRank = try ChessPosition(fen: "P6k/8/8/8/8/8/8/K7 w - - 0 1")
        #expect(FENManager.issues(in: pawnBackRank).contains(.pawnOnBackRank(Square("a8")!)))
        // Black to move while White is in check: the side that just moved left its king attacked.
        let wrongSide = try ChessPosition(fen: "4k3/8/8/8/8/8/4r3/4K3 b - - 0 1")
        #expect(FENManager.issues(in: wrongSide).contains(.opponentInCheck))
        let badCastle = try ChessPosition(fen: "4k3/8/8/8/8/8/8/4K3 w K - 0 1")
        #expect(FENManager.issues(in: badCastle).contains(.castlingRightsInconsistent("K")))
        #expect(FENManager.issues(in: .standard).isEmpty)
    }

    @Test func castlingKingsideAndQueenside() throws {
        let p = try ChessPosition(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
        let short = try p.applying(Move(uci: "e1g1")!)
        #expect(short[Square("f1")!] == Piece(.white, .rook))
        #expect(short[Square("h1")!] == nil)
        #expect(short.castling == [.blackKingside, .blackQueenside])
        #expect(p.san(for: Move(uci: "e1g1")!) == "O-O")
        #expect(p.san(for: Move(uci: "e1c1")!) == "O-O-O")
        let long = try short.applying(Move(uci: "e8c8")!)
        #expect(long[Square("d8")!] == Piece(.black, .rook))
        #expect(long.castling.isEmpty)
    }

    @Test func castlingThroughCheckIsIllegal() throws {
        // Black rook on f8 attacks f1: White may not castle kingside.
        let p = try ChessPosition(fen: "4kr2/8/8/8/8/8/8/R3K2R w KQ - 0 1")
        #expect(!p.isLegal(Move(uci: "e1g1")!))
        #expect(p.isLegal(Move(uci: "e1c1")!))
    }

    @Test func rookCaptureRemovesCastlingRight() throws {
        let p = try ChessPosition(fen: "r3k2r/8/8/8/8/8/6b1/R3K2R b KQkq - 0 1")
        let next = try p.applying(Move(uci: "g2h1")!)
        #expect(!next.castling.contains(.whiteKingside))
        #expect(next.castling.contains(.whiteQueenside))
    }

    @Test func enPassant() throws {
        var p = try ChessPosition(fen: "rnbqkbnr/ppp1pppp/8/8/3pP3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 3")
        #expect(p.fen.contains(" e3 "))
        let ep = Move(uci: "d4e3")!
        #expect(p.isEnPassant(ep))
        #expect(p.san(for: ep) == "dxe3")
        p = try p.applying(ep)
        #expect(p[Square("e4")!] == nil)
        #expect(p[Square("e3")!] == Piece(.black, .pawn))
    }

    @Test func enPassantSquareOmittedWhenNoCaptureIsPossible() throws {
        let p = try ChessPosition.standard.applying(Move(uci: "e2e4")!)
        #expect(p.enPassant == Square("e3"))
        #expect(p.fen == "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1")
    }

    @Test func promotion() throws {
        let p = try ChessPosition(fen: "7k/4P3/8/8/8/8/8/K7 w - - 0 1")
        let moves = p.legalMoves().filter { $0.from == Square("e7") }
        #expect(Set(moves.compactMap(\.promotion)) == Set(PieceKind.promotionChoices))
        let q = try p.applying(Move(uci: "e7e8q")!)
        #expect(q[Square("e8")!] == Piece(.white, .queen))
        #expect(p.san(for: Move(uci: "e7e8q")!) == "e8=Q+")
    }

    @Test func checkmateAndStalemate() throws {
        let mated = try ChessPosition(fen: "rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq - 1 3")
        #expect(mated.isCheckmate)
        let stale = try ChessPosition(fen: "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
        #expect(stale.isStalemate)
        #expect(!stale.isCheckmate)
    }

    @Test func sanDisambiguation() throws {
        let p = try ChessPosition(fen: "4k3/8/8/8/8/8/8/R4RK1 w - - 0 1")
        #expect(p.san(for: Move(uci: "a1d1")!) == "Rad1")
        // With the king on e1 blocking the h1 rook, no disambiguation is needed.
        let blocked = try ChessPosition(fen: "4k3/8/8/8/8/8/8/R3K2R w - - 0 1")
        #expect(blocked.san(for: Move(uci: "a1d1")!) == "Rd1")
        let files = try ChessPosition(fen: "4k3/8/8/R7/8/8/8/R3K3 w - - 0 1")
        #expect(files.san(for: Move(uci: "a1a3")!) == "R1a3")
        let mate = try ChessPosition(fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1")
        #expect(mate.san(for: Move(uci: "a1a8")!) == "Ra8#")
    }

    @Test func sanParsing() throws {
        let p = ChessPosition.standard
        #expect(p.move(fromSAN: "Nf3") == Move(uci: "g1f3"))
        #expect(p.move(fromSAN: "e4") == Move(uci: "e2e4"))
        #expect(p.move(fromSAN: "Ke2") == nil)
    }

    @Test func threefoldRepetition() throws {
        var game = ChessGame()
        for uci in ["g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8"] {
            try game.play(Move(uci: uci)!, source: .manual)
        }
        #expect(game.outcome == .threefoldRepetition)
    }

    @Test func insufficientMaterial() throws {
        #expect(try ChessPosition(fen: "8/8/8/8/8/8/8/K1k5 w - - 0 1").hasInsufficientMaterial)
        #expect(try ChessPosition(fen: "8/8/8/8/8/8/8/KNk5 w - - 0 1").hasInsufficientMaterial)
        #expect(!(try ChessPosition(fen: "8/8/8/8/8/8/8/KRk5 w - - 0 1").hasInsufficientMaterial))
    }

    @Test func gameHistoryUndoAndTruncate() throws {
        var game = ChessGame()
        for uci in ["e2e4", "e7e5", "g1f3"] { try game.play(Move(uci: uci)!, source: .manual) }
        #expect(game.moves.map(\.san) == ["e4", "e5", "Nf3"])
        game.undo()
        #expect(game.currentPosition.sideToMove == .white)
        game.truncate(toPly: 1)
        #expect(game.moves.count == 1)
        #expect(throws: Error.self) { try game.play(Move(uci: "e2e4")!, source: .manual) }
    }

    @Test func pgnExportAndImportRoundTrip() throws {
        var game = ChessGame(headers: ["White": "Player", "Black": "Stockfish"])
        for uci in ["e2e4", "e7e5", "d1h5", "b8c6", "f1c4", "g8f6", "h5f7"] {
            try game.play(Move(uci: uci)!, source: .manual)
        }
        let pgn = PGNManager.export(game)
        #expect(pgn.contains("[Result \"1-0\"]"))
        #expect(pgn.contains("1. e4 e5 2. Qh5 Nc6 3. Bc4 Nf6 4. Qxf7# 1-0"))
        let imported = try PGNManager.importGame(pgn)
        #expect(imported.currentPosition.fen == game.currentPosition.fen)
        #expect(imported.outcome == .checkmate(winner: .white))
    }

    @Test func pgnImportSkipsCommentsAndVariations() throws {
        let pgn = "1. e4 {best by test} e5 (1... c5 2. Nf3) 2. Nf3 $1 Nc6 *"
        let game = try PGNManager.importGame(pgn)
        #expect(game.moves.map(\.san) == ["e4", "e5", "Nf3", "Nc6"])
    }

    @Test func spokenMoves() throws {
        let p = try ChessPosition(fen: "r3k2r/8/8/8/2p5/8/8/R3K2R w KQkq - 0 1")
        #expect(MoveSpeech.phrase(for: Move(uci: "e1g1")!, in: p) == "Castle kingside")
        #expect(MoveSpeech.phrase(for: Move(uci: "a1a8")!, in: p).hasPrefix("Rook takes"))
        #expect(MoveSpeech.phrase(for: Move(uci: "g1f3")!, in: .standard) == "Knight to f 3")
    }
}
