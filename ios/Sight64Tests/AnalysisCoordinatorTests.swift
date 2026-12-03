import Foundation
import Testing
@testable import Sight64Core

/// Deterministic engine: replies after `delay`, with the request's own stateID.
final class FakeEngine: AnalysisEngine, @unchecked Sendable {
    let delay: Duration
    let lock = NSLock()
    var requests: [SearchRequest] = []
    init(delay: Duration = .milliseconds(50)) { self.delay = delay }

    func startEngine(configuration: EngineConfiguration) async throws {}
    func reconfigure(_ configuration: EngineConfiguration) async throws {}
    var name: String? { "Fake" }

    func search(_ request: SearchRequest) -> AsyncThrowingStream<EngineAnalysis, Error> {
        lock.withLock { requests.append(request) }
        let delay = self.delay
        return AsyncThrowingStream { c in
            let task = Task {
                try? await Task.sleep(for: delay)
                let move = request.position.legalMoves().sorted { $0.uci < $1.uci }.first
                let line = EngineLine(multipv: 1, depth: 10, selectiveDepth: nil, score: .centipawns(25), isBound: false,
                                      wdl: nil, pv: move.map { [$0] } ?? [], pvSAN: [])
                c.yield(EngineAnalysis(stateID: request.stateID, fen: request.position.fen, profile: request.profile,
                                       lines: [line], bestMove: move, nodes: 1, nodesPerSecond: 1, elapsedMilliseconds: 1,
                                       status: Task.isCancelled ? .cancelled : .completed, tablebaseHits: 0))
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
@Suite("Analysis coordinator")
struct AnalysisCoordinatorTests {
    @Test func publishesRecommendationForCurrentPosition() async throws {
        let c = AnalysisCoordinator(engine: FakeEngine())
        await c.startEngine()
        let id = c.setVerifiedPosition(.standard)
        c.analyzeCurrentPosition()
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.recommendation?.stateID == id)
        #expect(c.status == .ready)
    }

    @Test func staleResultIsDiscardedWhenPositionChanges() async throws {
        let c = AnalysisCoordinator(engine: FakeEngine(delay: .milliseconds(150)))
        await c.startEngine()
        var spoken: [Recommendation] = []
        c.onRecommendation = { spoken.append($0) }
        c.setVerifiedPosition(.standard)
        c.analyzeCurrentPosition()
        // The user moves before the search for the old position completes.
        try await Task.sleep(for: .milliseconds(30))
        let after = try ChessPosition.standard.applying(Move(uci: "e2e4")!)
        let newID = c.setVerifiedPosition(after)
        try await Task.sleep(for: .milliseconds(300))
        #expect(c.recommendation == nil)
        #expect(spoken.isEmpty)
        // A late result for the old state is rejected explicitly.
        c.receive(EngineAnalysis(stateID: 1, fen: ChessPosition.standard.fen, profile: .fast, lines: [], bestMove: Move(uci: "e2e4"),
                                 nodes: 0, nodesPerSecond: 0, elapsedMilliseconds: 0, status: .completed, tablebaseHits: 0))
        #expect(c.recommendation == nil)
        #expect(c.discardedStaleResults >= 1)
        c.analyzeCurrentPosition()
        try await Task.sleep(for: .milliseconds(300))
        #expect(c.recommendation?.stateID == newID)
        #expect(spoken.count == 1)
    }

    @Test func safetyGateBlocksAnalysisAndRecommendations() async throws {
        let c = AnalysisCoordinator(engine: FakeEngine())
        await c.startEngine()
        var blocked: String? = "Hand over the board"
        c.safetyGate = { blocked }
        c.setVerifiedPosition(.standard)
        c.analyzeCurrentPosition()
        #expect(c.status == .unavailable("Hand over the board"))
        blocked = nil
        c.analyzeCurrentPosition()
        // Gate closes again while the search runs: no recommendation may appear.
        blocked = "Position needs review"
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.recommendation == nil)
    }

    @Test func refusesTerminalAndInvalidPositions() async throws {
        let c = AnalysisCoordinator(engine: FakeEngine())
        await c.startEngine()
        c.setVerifiedPosition(try ChessPosition(fen: "rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq - 1 3"))
        c.analyzeCurrentPosition()
        #expect(c.status == .unavailable("Checkmate — no moves to analyze"))
        c.setVerifiedPosition(try ChessPosition(fen: "8/8/8/8/8/8/8/K7 w - - 0 1"))
        c.analyzeCurrentPosition()
        if case .unavailable = c.status {} else { Issue.record("invalid position must not be analysed") }
    }

    @Test func stateIDsAreUniqueAndIncreasing() {
        let c = AnalysisCoordinator(engine: FakeEngine())
        let a = c.setVerifiedPosition(.standard)!
        let b = c.setVerifiedPosition(.standard)!
        #expect(b > a)
    }
}

@Suite("Input routing")
struct InputRoutingTests {
    final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var actions: [AnalysisAction] = []
        func add(_ a: AnalysisAction) { lock.withLock { actions.append(a) } }
        var all: [AnalysisAction] { lock.withLock { actions } }
    }

    @Test func actionButtonTriggersAnalysis() async throws {
        let rec = Recorder()
        let router = AnalysisActionRouter { a, _ in rec.add(a) }
        let sim = SimulatedInputAdapter()
        router.attach(sim)
        sim.pressActionButton(at: 1000)
        try await Task.sleep(for: .milliseconds(50))
        #expect(rec.all == [.analyzeCurrentPosition])
    }

    @Test func derivedDoublePressIsOptInAndUsesTimestamps() async throws {
        let rec = Recorder()
        var mapping = InputMapping()
        mapping.deriveActionButtonDoublePress = true
        let router = AnalysisActionRouter(mapping: mapping) { a, _ in rec.add(a) }
        router.handle(.actionButton(timestampMs: 1000), from: "test")
        router.handle(.actionButton(timestampMs: 1200), from: "test")
        try await Task.sleep(for: .milliseconds(500))
        #expect(rec.all == [.repeatRecommendation])
        router.handle(.actionButton(timestampMs: 5000), from: "test")
        try await Task.sleep(for: .milliseconds(500))
        #expect(rec.all == [.repeatRecommendation, .analyzeCurrentPosition])
    }

    @Test func captureButtonIgnoredUnlessEnabled() {
        let rec = Recorder()
        let router = AnalysisActionRouter { a, _ in rec.add(a) }
        router.handle(.captureButton(.shortPress, timestampMs: 0), from: "test")
        #expect(rec.all.isEmpty)
        var m = InputMapping()
        m.useCaptureButton = true
        router.mapping = m
        router.handle(.captureButton(.hold, timestampMs: 0), from: "test")
        #expect(rec.all == [.stopAnalysis])
    }

    @Test func keyboardShortcuts() {
        let rec = Recorder()
        let router = AnalysisActionRouter { a, _ in rec.add(a) }
        router.handleKey("A")
        router.handleKey("r")
        router.handleKey("z")
        #expect(rec.all == [.analyzeCurrentPosition, .repeatRecommendation])
    }
}

@Suite("Geometry")
struct GeometryTests {
    @Test func homographyRoundTrip() throws {
        let corners = BoardCorners(topLeft: Point2(100, 120), topRight: Point2(520, 90), bottomRight: Point2(600, 480), bottomLeft: Point2(60, 430))
        let h = try #require(corners.boardToImage)
        let p = h.apply(Point2(8, 8))
        #expect(abs(p.x - 600) < 1e-6 && abs(p.y - 480) < 1e-6)
        let inv = try #require(h.inverse)
        let back = inv.apply(h.apply(Point2(3.5, 2.25)))
        #expect(abs(back.x - 3.5) < 1e-9 && abs(back.y - 2.25) < 1e-9)
    }

    @Test func cornerOrderingIsClockwiseFromTopLeft() throws {
        let q = try #require(BoardCorners(unordered: [Point2(500, 500), Point2(0, 0), Point2(500, 0), Point2(0, 500)]))
        #expect(q.topLeft == Point2(0, 0))
        #expect(q.topRight == Point2(500, 0))
        #expect(q.bottomRight == Point2(500, 500))
        #expect(q.bottomLeft == Point2(0, 500))
    }

    @Test func orientationMappingIsABijectionForEveryRotation() {
        for o in BoardOrientation.all {
            var seen = Set<Square>()
            for r in 0..<8 { for c in 0..<8 { seen.insert(o.square(column: c, row: r)) } }
            #expect(seen.count == 64)
            for s in Square.all {
                let cell = o.cell(of: s)
                #expect(o.square(column: cell.column, row: cell.row) == s)
            }
        }
        #expect(BoardOrientation.whiteAtBottom.square(column: 0, row: 7) == Square("a1"))
        #expect(BoardOrientation.blackAtBottom.square(column: 0, row: 7) == Square("h8"))
        #expect(BoardOrientation(rotation: 1).square(column: 0, row: 0) == Square("a1"))
    }

    @Test func canonicalLogitOrderMapsA8First() {
        var logits = [Float](repeating: -10, count: 64 * 13)
        logits[0 * 13 + SquareClass.blackRook.rawValue] = 10   // index 0 = a8
        logits[63 * 13 + SquareClass.whiteRook.rawValue] = 10  // index 63 = h1
        for k in 1..<63 { logits[k * 13] = 10 }
        let obs = BoardObservation.fromCanonicalLogits(logits, source: "t", latencyMilliseconds: 0)
        #expect(obs.argmaxPlacement[Square("a8")!] == Piece(.black, .rook))
        #expect(obs.argmaxPlacement[Square("h1")!] == Piece(.white, .rook))
        #expect(obs.argmaxPlacement.pieceCount == 2)
    }

    @Test func antialiasedResizeMatchesBoxAverageForIntegerDownscale() {
        // 4×4 → 2×2: triangle filter over a constant region preserves the value.
        var img = RGBAImage(width: 4, height: 4, fill: 0)
        for i in 0..<16 { img.pixels[i * 4] = 200; img.pixels[i * 4 + 1] = 100; img.pixels[i * 4 + 2] = 50 }
        let out = AntialiasedResize.resizeRGB(img, width: 2, height: 2)
        #expect(out.count == 12)
        #expect(abs(out[0] - 200) < 1e-3 && abs(out[1] - 100) < 1e-3 && abs(out[2] - 50) < 1e-3)
    }
}
