import Foundation
import Testing
@testable import Sight64Core

/// Builds a synthetic recogniser output that puts `confidence` on the true
/// class of every square and spreads the rest evenly.
func observation(of placement: BoardPlacement, confidence: Float = 0.96,
                 overrides: [Square: [SquareClass: Float]] = [:]) -> BoardObservation {
    var probs = [Float](repeating: 0, count: 64 * 13)
    for s in Square.all {
        if let custom = overrides[s] {
            let total = custom.values.reduce(0, +)
            for (cls, p) in custom { probs[s.index * 13 + cls.rawValue] = p / total }
            continue
        }
        let truth = SquareClass(piece: placement[s])
        for c in SquareClass.allCases {
            probs[s.index * 13 + c.rawValue] = c == truth ? confidence : (1 - confidence) / 12
        }
    }
    let occ = Square.all.map { 1 - probs[$0.index * 13] }
    return BoardObservation(probabilities: probs, occupancy: occ, source: "synthetic", latencyMilliseconds: 0)
}

func occupancyObservation(of placement: BoardPlacement, confidence: Float = 0.95) -> BoardObservation {
    let occ = Square.all.map { placement[$0] == nil ? 1 - confidence : confidence }
    return BoardObservation(probabilities: nil, occupancy: occ, source: "occupancy", latencyMilliseconds: 0)
}

func position(_ moves: [String], from start: ChessPosition = .standard) throws -> ChessPosition {
    try moves.reduce(start) { try $0.applying(Move(uci: $1)!) }
}

@Suite("Legal transition matching")
struct TransitionMatcherTests {
    let matcher = TransitionMatcher()

    @Test func recognisesNormalMove() throws {
        let after = try position(["e2e4"])
        guard case .move(let c) = matcher.evaluate(from: .standard, observation: observation(of: after.placement)) else {
            Issue.record("expected a move"); return
        }
        #expect(c.moves == [Move(uci: "e2e4")!])
        #expect(c.san == ["e4"])
    }

    @Test func unchangedBoard() {
        guard case .unchanged = matcher.evaluate(from: .standard, observation: observation(of: ChessPosition.standard.placement)) else {
            Issue.record("expected unchanged"); return
        }
    }

    @Test func recognisesCapture() throws {
        let before = try position(["e2e4", "d7d5"])
        let after = try before.applying(Move(uci: "e4d5")!)
        guard case .move(let c) = matcher.evaluate(from: before, observation: observation(of: after.placement)) else {
            Issue.record("expected capture"); return
        }
        #expect(c.san == ["exd5"])
    }

    @Test func recognisesCastling() throws {
        let before = try ChessPosition(fen: "r3k2r/pppppppp/8/8/8/8/PPPPPPPP/R3K2R w KQkq - 0 1")
        let after = try before.applying(Move(uci: "e1g1")!)
        guard case .move(let c) = matcher.evaluate(from: before, observation: observation(of: after.placement)) else {
            Issue.record("expected castling"); return
        }
        #expect(c.san == ["O-O"])
    }

    @Test func recognisesEnPassant() throws {
        let before = try ChessPosition(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2")
        let after = try before.applying(Move(uci: "e5d6")!)
        guard case .move(let c) = matcher.evaluate(from: before, observation: observation(of: after.placement)) else {
            Issue.record("expected en passant"); return
        }
        #expect(c.san == ["exd6"])
    }

    @Test func recognisesPromotionPieceWhenModelSeesIt() throws {
        let before = try ChessPosition(fen: "7k/4P3/8/8/8/8/8/K7 w - - 0 1")
        let after = try before.applying(Move(uci: "e7e8n")!)
        guard case .move(let c) = matcher.evaluate(from: before, observation: observation(of: after.placement)) else {
            Issue.record("expected underpromotion"); return
        }
        #expect(c.moves.first?.promotion == .knight)
    }

    @Test func occupancyOnlyPromotionIsAmbiguous() throws {
        let before = try ChessPosition(fen: "7k/4P3/8/8/8/8/8/K7 w - - 0 1")
        let after = try before.applying(Move(uci: "e7e8q")!)
        guard case .ambiguous(let cs) = matcher.evaluate(from: before, observation: occupancyObservation(of: after.placement)) else {
            Issue.record("expected ambiguity"); return
        }
        #expect(Set(cs.compactMap { $0.moves.first?.promotion }).count >= 2)
    }

    @Test func liftedPieceIsNeverAMove() throws {
        // The e2 pawn has been lifted: e2 empty, nothing appeared anywhere.
        var lifted = ChessPosition.standard.placement
        lifted[Square("e2")!] = nil
        let decision = matcher.evaluate(from: .standard, observation: observation(of: lifted))
        if case .move = decision { Issue.record("a lifted piece must not be accepted as a move") }
    }

    @Test func illegalObservationIsInconsistent() throws {
        // A white knight teleports to e5: no legal move does that.
        var weird = ChessPosition.standard.placement
        weird[Square("g1")!] = nil
        weird[Square("e5")!] = Piece(.white, .knight)
        guard case .inconsistent = matcher.evaluate(from: .standard, observation: observation(of: weird)) else {
            Issue.record("expected inconsistent"); return
        }
    }

    @Test func singleMisrecognisedSquareStillMatchesLegalMove() throws {
        let after = try position(["g1f3"])
        // The model mistakes the a8 rook for a queen with 0.9 confidence; the move is still clear.
        let obs = observation(of: after.placement, overrides: [Square("a8")!: [.blackQueen: 0.9, .blackRook: 0.1]])
        guard case .move(let c) = matcher.evaluate(from: .standard, observation: obs) else {
            Issue.record("expected a move"); return
        }
        #expect(c.san == ["Nf3"])
    }

    @Test func bothSidesMovedBetweenLooks() throws {
        let after = try position(["e2e4", "e7e5"])
        guard case .move(let c) = matcher.evaluate(from: .standard, observation: observation(of: after.placement)) else {
            Issue.record("expected two plies"); return
        }
        #expect(c.san == ["e4", "e5"])
    }
}

@Suite("Temporal tracker")
struct TemporalTrackerTests {
    func still(_ t: Double, changed: [Int] = []) -> FrameEvidence {
        var change = [Float](repeating: 0, count: 64)
        for k in changed { change[k] = 0.5 }
        return FrameEvidence(timestamp: t, boardFound: true, boardConfidence: 0.9, boardMotion: 0, sceneMotion: 0.005,
                             changeFromReference: change)
    }

    func moving(_ t: Double, changed: Int = 3) -> FrameEvidence {
        var change = [Float](repeating: 0, count: 64)
        for k in 0..<changed { change[k] = 0.6 }
        return FrameEvidence(timestamp: t, boardFound: true, boardConfidence: 0.9, boardMotion: 0, sceneMotion: 0.2,
                             changeFromReference: change)
    }

    func confirmedTracker() -> TemporalTracker {
        var t = TemporalTracker()
        _ = t.confirm(.standard)
        return t
    }

    @Test func calibrationRequestsRecognitionOnlyWhenStill() {
        var t = TemporalTracker()
        #expect(t.ingest(moving(0)).isEmpty)
        #expect(t.state == .detecting)
        _ = t.ingest(still(0.1))
        let effects = t.ingest(still(0.7))
        #expect(t.state == .calibrating)
        #expect(effects.contains { if case .requestRecognition = $0 { true } else { false } })
    }

    @Test func moveIsCommittedOnlyAfterSettlingAndTwoAgreeingRecognitions() throws {
        var t = confirmedTracker()
        let after = try position(["e2e4"])
        // Hand moves over the board.
        for i in 0..<5 { #expect(t.ingest(moving(Double(i) * 0.05)).isEmpty) }
        #expect(t.state == .moveInProgress)
        // Scene settles with two changed cells.
        _ = t.ingest(still(0.3, changed: [12, 28]))
        #expect(t.ingest(still(0.5, changed: [12, 28])).isEmpty)  // still settling
        let request = t.ingest(still(0.8, changed: [12, 28]))
        #expect(request.contains { if case .requestRecognition = $0 { true } else { false } })
        #expect(t.state == .verifyingMove)
        // First recognition: agrees, asks again.
        let first = t.ingest(observation(of: after.placement))
        #expect(first.contains { if case .requestRecognition = $0 { true } else { false } })
        #expect(t.confirmedPosition == .standard)
        // Second recognition: commit.
        let second = t.ingest(observation(of: after.placement))
        #expect(second.contains { if case .commitMoves(let c) = $0 { c.san == ["e4"] } else { false } })
        #expect(t.state == .positionConfirmed)
        #expect(t.confirmedPosition?.fen == after.fen)
    }

    @Test func disagreeingRecognitionsDoNotCommit() throws {
        var t = confirmedTracker()
        _ = t.ingest(still(0.0, changed: [12]))
        _ = t.ingest(still(0.6, changed: [12]))
        _ = t.ingest(observation(of: try position(["e2e4"]).placement))
        let effects = t.ingest(observation(of: try position(["e2e3"]).placement))
        #expect(!effects.contains { if case .commitMoves = $0 { true } else { false } })
        #expect(t.confirmedPosition == .standard)
    }

    @Test func cameraShakeNeverTriggersRecognition() {
        var t = confirmedTracker()
        for i in 0..<40 {
            let e = i % 2 == 0 ? moving(Double(i) * 0.03, changed: 2) : still(Double(i) * 0.03, changed: [3])
            #expect(!t.ingest(e).contains { if case .requestRecognition = $0 { true } else { false } })
        }
    }

    @Test func handOverBoardIsOcclusion() {
        var t = confirmedTracker()
        _ = t.ingest(moving(0, changed: 20))
        #expect(t.state == .occluded)
        #expect(!t.state.allowsRecommendations)
    }

    @Test func briefBoardLossKeepsPositionAndLongLossResets() {
        var t = confirmedTracker()
        _ = t.ingest(still(0))
        let lost = FrameEvidence(timestamp: 0.5, boardFound: false, boardConfidence: 0, boardMotion: 0, sceneMotion: 0, changeFromReference: [])
        _ = t.ingest(lost)
        #expect(t.state == .occluded)
        var later = lost
        later.timestamp = 3
        _ = t.ingest(later)
        #expect(t.state == .noBoard)
        #expect(t.confirmedPosition == .standard)  // the verified position survives
    }

    @Test func liftedPieceLeadsToReviewNotACommit() {
        var t = confirmedTracker()
        _ = t.ingest(still(0, changed: [12]))
        _ = t.ingest(still(0.6, changed: [12]))
        var lifted = ChessPosition.standard.placement
        lifted[Square("e2")!] = nil
        let effects = t.ingest(observation(of: lifted))
        #expect(!effects.contains { if case .commitMoves = $0 { true } else { false } })
        #expect(t.confirmedPosition == .standard)
    }

    @Test func userResolutionCommits() throws {
        var t = confirmedTracker()
        let after = try position(["d2d4"])
        let c = TransitionCandidate(moves: [Move(uci: "d2d4")!], san: ["d4"], resulting: after, logLikelihood: 0, posterior: 1, contradictions: [])
        let effects = t.resolve(with: c)
        #expect(effects.contains { if case .commitMoves = $0 { true } else { false } })
        #expect(t.confirmedPosition == after)
    }

    @Test func recommendationsBlockedUnlessStable() {
        for s in TrackingState.allCases {
            #expect(s.allowsRecommendations == (s == .stable || s == .positionConfirmed))
        }
    }
}
