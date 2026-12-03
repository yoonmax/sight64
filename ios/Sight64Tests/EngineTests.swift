import Foundation
import Testing
@testable import Sight64Core

@Suite("UCI parsing")
struct UCIParserTests {
    @Test func parsesInfoLineWithMultiPVAndWDL() {
        let line = "info depth 18 seldepth 25 multipv 2 score cp -34 upperbound wdl 40 800 160 nodes 123456 nps 987654 hashfull 12 tbhits 0 time 125 pv e7e5 g1f3 b8c6"
        guard case .info(let info) = UCIParser.parse(line) else { Issue.record("not info"); return }
        #expect(info.depth == 18)
        #expect(info.selectiveDepth == 25)
        #expect(info.multipv == 2)
        #expect(info.centipawns == -34)
        #expect(info.upperBound)
        #expect(info.nodes == 123456)
        #expect(info.timeMilliseconds == 125)
        #expect(info.pv == ["e7e5", "g1f3", "b8c6"])
        #expect(info.wdl?.0 == 40)
    }

    @Test func scoresAreConvertedToWhitePerspective() {
        guard case .info(let info) = UCIParser.parse("info depth 5 score cp 120 pv e7e5") else { return }
        #expect(info.score(sideToMove: .white) == .centipawns(120))
        #expect(info.score(sideToMove: .black) == .centipawns(-120))
        guard case .info(let mate) = UCIParser.parse("info depth 5 score mate -3 pv e7e5") else { return }
        // Side to move (Black) gets mated in 3 → White mates in 3.
        #expect(mate.score(sideToMove: .black) == .mate(3))
        #expect(mate.whitePerspectiveWDL(sideToMove: .black) == nil)
    }

    @Test func wdlIsFlippedForBlack() {
        guard case .info(let info) = UCIParser.parse("info depth 5 score cp 50 wdl 300 600 100 pv e7e5") else { return }
        #expect(info.whitePerspectiveWDL(sideToMove: .black) == WinDrawLoss(win: 100, draw: 600, loss: 300))
    }

    @Test func parsesBestMove() {
        #expect(UCIParser.parse("bestmove e2e4 ponder e7e5") == .bestMove("e2e4", ponder: "e7e5"))
        #expect(UCIParser.parse("bestmove (none)") == .bestMove("(none)", ponder: nil))
    }

    @Test func scoreFormatting() {
        #expect(EngineScore.centipawns(34).displayString == "+0.34")
        #expect(EngineScore.centipawns(-120).displayString == "−1.20")
        #expect(EngineScore.mate(3).displayString == "M3")
        #expect(EngineScore.mate(-2).displayString == "−M2")
        #expect(EngineScore.mate(2).sortValue > EngineScore.centipawns(5000).sortValue)
        #expect(EngineScore.mate(-2).sortValue < EngineScore.centipawns(-5000).sortValue)
        #expect(EngineScore.centipawns(-300).relative(to: .black) == .centipawns(300))
    }

    @Test func pvDecodingStopsAtIllegalMove() {
        let (moves, san) = SearchSession.decodePV(["e2e4", "e7e5", "e1e8", "g1f3"], from: .standard)
        #expect(moves.map(\.uci) == ["e2e4", "e7e5"])
        #expect(san == ["e4", "e5"])
    }
}

/// These tests run the real Stockfish 19 engine in-process.
@Suite("Stockfish 19", .serialized)
struct StockfishIntegrationTests {
    static func startedEngine() async throws -> StockfishEngine {
        let directory = try #require(EngineResources.networkDirectory(), "Run scripts/fetch_nnue.sh first")
        let engine = StockfishEngine.shared
        try await engine.start(networkDirectory: directory, configuration: EngineConfiguration(threads: 2, hashMegabytes: 32))
        return engine
    }

    @Test func identifiesAsStockfish19() async throws {
        let engine = try await Self.startedEngine()
        let name = await engine.engineName
        #expect(name?.hasPrefix("Stockfish 19") == true)
    }

    @Test func findsMateInOne() async throws {
        let engine = try await Self.startedEngine()
        let position = try ChessPosition(fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1")
        let result = try await engine.bestAnalysis(SearchRequest(stateID: 1, position: position, profile: .fast, depth: 8))
        #expect(result.bestMove == Move(uci: "a1a8"))
        #expect(result.score == .mate(1))
        #expect(result.status == .completed)
        #expect(result.stateID == 1)
    }

    @Test func blackMateIsReportedFromWhitePerspective() async throws {
        let engine = try await Self.startedEngine()
        // Black to move, mate in one with ...Qh4# (fool's mate setup).
        let position = try ChessPosition(fen: "rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq g3 0 2")
        let result = try await engine.bestAnalysis(SearchRequest(stateID: 2, position: position, profile: .fast, depth: 6))
        #expect(result.bestMove == Move(uci: "d8h4"))
        #expect(result.score == .mate(-1))
    }

    @Test func multiPVReturnsDistinctLegalLines() async throws {
        let engine = try await Self.startedEngine()
        let result = try await engine.bestAnalysis(
            SearchRequest(stateID: 3, position: .standard, profile: .deep, depth: 10, multiPV: 3))
        #expect(result.lines.count == 3)
        let firstMoves = result.lines.compactMap(\.pv.first)
        #expect(Set(firstMoves).count == 3)
        for move in firstMoves { #expect(ChessPosition.standard.isLegal(move)) }
        #expect(result.lines.map(\.multipv) == [1, 2, 3])
    }

    @Test func newSearchPreemptsOldSearch() async throws {
        let engine = try await Self.startedEngine()
        let long = engine.analyze(SearchRequest(stateID: 10, position: .standard, profile: .deep, moveTimeMilliseconds: 30_000))
        let collector = Task { () -> EngineAnalysis? in
            var last: EngineAnalysis?
            for try await s in long { last = s }
            return last
        }
        try await Task.sleep(for: .milliseconds(300))
        let start = Date()
        let position = try ChessPosition(fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1")
        let quick = try await engine.bestAnalysis(SearchRequest(stateID: 11, position: position, profile: .fast, depth: 6))
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(quick.stateID == 11)
        #expect(quick.bestMove == Move(uci: "a1a8"))
        let old = try await collector.value
        #expect(old?.stateID == 10)
        #expect(old?.status == .cancelled)
    }

    @Test func consumerCancellationStopsTheSearch() async throws {
        let engine = try await Self.startedEngine()
        let stream = engine.analyze(SearchRequest(stateID: 20, position: .standard, profile: .deep, moveTimeMilliseconds: 60_000))
        let task = Task { for try await _ in stream {} }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let start = Date()
        let next = try await engine.bestAnalysis(SearchRequest(stateID: 21, position: .standard, profile: .fast, depth: 4))
        #expect(next.stateID == 21)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func rejectsInvalidPositionsBeforeTheyReachTheEngine() async throws {
        let engine = try await Self.startedEngine()
        let noKing = try ChessPosition(fen: "8/8/8/8/8/8/8/K7 w - - 0 1")
        await #expect(throws: EngineError.self) {
            _ = try await engine.bestAnalysis(SearchRequest(stateID: 30, position: noKing, profile: .fast, depth: 2))
        }
        // The engine must still work afterwards.
        let ok = try await engine.bestAnalysis(SearchRequest(stateID: 31, position: .standard, profile: .fast, depth: 3))
        #expect(ok.bestMove != nil)
    }

    @Test func reconfiguresThreadsAndHash() async throws {
        let engine = try await Self.startedEngine()
        try await engine.configure(EngineConfiguration(threads: 1, hashMegabytes: 16))
        let ok = try await engine.bestAnalysis(SearchRequest(stateID: 40, position: .standard, profile: .fast, depth: 5))
        #expect(ok.bestMove != nil)
        try await engine.configure(EngineConfiguration(threads: 2, hashMegabytes: 32))
    }
}
