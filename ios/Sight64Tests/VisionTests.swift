import CoreGraphics
import Foundation
import Testing
@testable import Sight64Core

/// Renders a synthetic board seen under a known perspective, with a frame
/// border, a textured background and optional "pieces" (dark/light discs).
/// Synthetic images verify geometry; real-photo accuracy is measured
/// separately on ChessReD (docs/VISION_BENCHMARKS.md).
func renderSyntheticBoard(width: Int = 960, height: Int = 720, corners: BoardCorners,
                          pieces: [Square: Bool] = [:], noise: Double = 6, seed: UInt64 = 1) -> RGBAImage {
    var img = RGBAImage(width: width, height: height)
    guard let inv = corners.boardToImage?.inverse else { return img }
    var rng = SplitMix64(seed: seed)
    for y in 0..<height {
        for x in 0..<width {
            let g = inv.apply(Point2(Double(x) + 0.5, Double(y) + 0.5))
            var v: Double
            if g.x >= 0, g.x < 8, g.y >= 0, g.y < 8 {
                let col = Int(g.x), row = Int(g.y)
                v = (col + row) % 2 == 0 ? 225 : 70
                let sq = BoardOrientation.whiteAtBottom.square(column: col, row: row)
                if let white = pieces[sq] {
                    let dx = g.x - Double(col) - 0.5, dy = g.y - Double(row) - 0.5
                    if dx * dx + dy * dy < 0.09 { v = white ? 245 : 25 }
                }
            } else if g.x >= -0.5, g.x < 8.5, g.y >= -0.5, g.y < 8.5 {
                v = 200  // printed border
            } else {
                v = 120 + 20 * sin(Double(x) * 0.05) * cos(Double(y) * 0.07)  // table texture
            }
            v += Double(Int.random(in: -100...100, using: &rng)) / 100 * noise
            let b = UInt8(clamping: Int(v))
            let i = (y * width + x) * 4
            img.pixels[i] = b; img.pixels[i + 1] = b; img.pixels[i + 2] = b; img.pixels[i + 3] = 255
        }
    }
    return img
}

func cornerErrorInSquares(_ found: BoardCorners, _ truth: BoardCorners) -> Double {
    let square = sqrt(truth.area) / 8
    return (0..<4).map { found.rotatedLabels(by: $0).maxDisplacement(to: truth) }.min()! / square
}

@Suite("Board detection (synthetic)")
struct BoardDetectionTests {
    static let views: [BoardCorners] = [
        // top-down
        BoardCorners(topLeft: Point2(240, 120), topRight: Point2(720, 120), bottomRight: Point2(720, 600), bottomLeft: Point2(240, 600)),
        // seated eye level: strong foreshortening
        BoardCorners(topLeft: Point2(300, 200), topRight: Point2(660, 205), bottomRight: Point2(860, 560), bottomLeft: Point2(110, 550)),
        // rotated and tilted
        BoardCorners(topLeft: Point2(420, 90), topRight: Point2(800, 300), bottomRight: Point2(560, 650), bottomLeft: Point2(170, 400)),
    ]

    @Test("Finds the board under perspective", arguments: 0..<3)
    func detectsBoard(view: Int) throws {
        let truth = Self.views[view]
        let image = renderSyntheticBoard(corners: truth)
        var detector = BoardDetector()
        detector.useVisionRectangles = false
        let det = try #require(detector.detect(in: image))
        #expect(cornerErrorInSquares(det.corners, truth) < 0.3)
        #expect(det.confidence > 0.5)
    }

    @Test func detectsBoardWithStartingPositionPieces() throws {
        let truth = Self.views[1]
        var pieces: [Square: Bool] = [:]
        for s in Square.all where s.rank <= 1 { pieces[s] = true }
        for s in Square.all where s.rank >= 6 { pieces[s] = false }
        let image = renderSyntheticBoard(corners: truth, pieces: pieces)
        var detector = BoardDetector()
        detector.useVisionRectangles = false
        let det = try #require(detector.detect(in: image))
        #expect(cornerErrorInSquares(det.corners, truth) < 0.4)
    }

    @Test func noBoardInPlainImage() {
        var img = RGBAImage(width: 640, height: 480, fill: 128)
        for i in 0..<(640 * 480) { img.pixels[i * 4 + 3] = 255 }
        var detector = BoardDetector()
        detector.useVisionRectangles = false
        #expect(detector.detect(in: img) == nil)
    }

    @Test func rectificationPutsSquaresInTheRightCells() throws {
        let truth = Self.views[2]
        let image = renderSyntheticBoard(corners: truth, noise: 0)
        let rect = try #require(PerspectiveCorrector.rectify(image, corners: truth, size: 256))
        let gray = rect.grayscale()
        // Board-view cell (0,0) is light in the renderer; (1,0) is dark.
        #expect(gray[16, 16] > 180)
        #expect(gray[48, 16] < 110)
        #expect(gray[48, 48] > 180)
    }

    @Test func squareIndexingFollowsOrientation() {
        // White at bottom: the bottom-left cell is a1 and it is dark.
        let a1 = BoardOrientation.whiteAtBottom.square(column: 0, row: 7)
        #expect(a1 == Square("a1"))
        #expect(!a1.isLight)
        #expect(BoardOrientation.whiteAtBottom.square(column: 7, row: 0) == Square("h8"))
        #expect(BoardOrientation.blackAtBottom.square(column: 7, row: 0) == Square("a1"))
    }

    @Test func occupancyAnalyzerSeesPiecesAndChanges() throws {
        let truth = Self.views[0]
        var pieces: [Square: Bool] = [:]
        // Dark piece on light squares (d7 → d5). A white piece on a light square
        // has little contrast in this flat renderer; real pieces add shading.
        pieces[Square("e2")!] = true
        pieces[Square("d7")!] = false
        let before = renderSyntheticBoard(corners: truth, pieces: pieces, noise: 2)
        pieces[Square("d7")!] = nil
        pieces[Square("d5")!] = false
        let after = renderSyntheticBoard(corners: truth, pieces: pieces, noise: 2, seed: 2)
        let analyzer = OccupancyAnalyzer()
        let a = try #require(analyzer.signature(of: before, corners: truth, timestamp: 0))
        let b = try #require(analyzer.signature(of: after, corners: truth, timestamp: 1))
        let change = analyzer.change(from: a, to: b)
        let changed = Set(change.indices.filter { change[$0] > 0.12 }.map {
            BoardOrientation.whiteAtBottom.square(column: $0 % 8, row: $0 / 8)
        })
        #expect(changed == [Square("d7")!, Square("d5")!], "changed: \(changed.map(\.name).sorted()) values: \(change.map { String(format: "%.2f", $0) })")
        let occ = analyzer.occupancyEstimate(b)
        let cell = BoardOrientation.whiteAtBottom.cell(of: Square("d5")!)
        #expect(occ[cell.row * 8 + cell.column] > 0.5)
    }
}

@Suite("Frame pipeline (synthetic)")
struct FramePipelineTests {
    @Test func pipelineTracksBoardAndRequestsCalibration() async throws {
        let truth = BoardDetectionTests.views[0]
        let image = renderSyntheticBoard(corners: truth, noise: 2)
        let cg = try #require(image.makeCGImage())
        var config = PipelineConfiguration()
        config.tracker.settleTime = 0
        let pipeline = FrameProcessingPipeline(configuration: config)
        var last: PipelineSnapshot?
        for i in 0..<4 {
            let frame = CameraFrame(image: cg, captureTime: Double(i), arrivalTime: ProcessInfo.processInfo.systemUptime,
                                    source: .recordedVideo, sequenceNumber: i)
            last = await pipeline.process(frame)
        }
        let snap = try #require(last)
        #expect(snap.detection != nil)
        #expect(snap.trackingState == .calibrating)
        #expect(snap.timings.total > 0)
    }

    @Test func confirmedPositionIsStableOnUnchangedFrames() async throws {
        let truth = BoardDetectionTests.views[0]
        let cg = try #require(renderSyntheticBoard(corners: truth, noise: 2).makeCGImage())
        var config = PipelineConfiguration()
        config.tracker.settleTime = 0
        let pipeline = FrameProcessingPipeline(configuration: config)
        _ = await pipeline.process(CameraFrame(image: cg, captureTime: 0, source: .recordedVideo, sequenceNumber: 0))
        await pipeline.confirm(position: .standard, orientation: .whiteAtBottom)
        var snap: PipelineSnapshot?
        for i in 1..<5 {
            snap = await pipeline.process(CameraFrame(image: cg, captureTime: Double(i), source: .recordedVideo, sequenceNumber: i))
        }
        #expect(snap?.trackingState == .stable)
        #expect(snap?.changedCells == 0)
    }
}
