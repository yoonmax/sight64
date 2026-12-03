// sight64-bench — measurement tool for the sight64 vision pipeline and engine.
//
//   swift run -c release sight64-bench engine
//   swift run -c release sight64-bench perft
//   swift run -c release sight64-bench detect photo.jpg [--out overlay.png]
//   swift run -c release sight64-bench recognize photo.jpg [--model nano|lite]
//   swift run -c release sight64-bench chessred <manifest.json> --root <dir> [--limit N] [--out results.json]
//
// Every number this tool prints is measured on the machine it runs on.

import CoreGraphics
import CoreML
import Foundation
import Sight64Core

func arg(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
    return a[i + 1]
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

func machineDescription() -> String {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
    let cpu = String(cString: buf)
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    return "\(cpu), \(ProcessInfo.processInfo.activeProcessorCount) cores, macOS \(os)"
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
}

// MARK: - engine

func runEngine() async throws {
    guard let dir = EngineResources.networkDirectory() else { fatalError("NNUE missing; run scripts/fetch_nnue.sh") }
    let engine = StockfishEngine.shared
    print("Machine: \(machineDescription())")
    let positions: [(String, String)] = [
        ("start", ChessPosition.standardFEN),
        ("kiwipete", "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"),
        ("middlegame", "r1bq1rk1/pp2bppp/2n1pn2/3p4/2PP4/2N1PN2/PP2BPPP/R2QKB1R w KQ - 0 8"),
        ("endgame", "8/5pk1/6p1/8/3R4/6P1/5PKP/3r4 w - - 0 40"),
    ]
    for threads in [1, 2, 4] {
        try await engine.start(networkDirectory: dir, configuration: EngineConfiguration(threads: threads, hashMegabytes: 64))
        try await engine.newGame()
        for profile in [AnalysisProfile.fast, .balanced] {
            var nps: [Double] = []
            var depths: [Int] = []
            for (_, fen) in positions {
                let r = try await engine.bestAnalysis(SearchRequest(stateID: 1, position: try ChessPosition(fen: fen), profile: profile))
                nps.append(Double(r.nodesPerSecond))
                depths.append(r.depth)
            }
            let meanNPS = nps.reduce(0, +) / Double(nps.count)
            print(String(format: "threads=%d profile=%-8@ movetime=%5dms  mean nps=%8.0fk  depths=%@",
                         threads, profile.title as NSString, profile.defaultMoveTimeMilliseconds,
                         meanNPS / 1000, depths.map(String.init).joined(separator: ",") as NSString))
        }
        // Time to fixed depth from the start position.
        for depth in [12, 16, 20] {
            try await engine.newGame()
            let t0 = now()
            let r = try await engine.bestAnalysis(SearchRequest(stateID: 2, position: .standard, profile: .deep, depth: depth, multiPV: 1))
            print(String(format: "threads=%d depth %d from start: %.0f ms (best %@)", threads, depth, now() - t0, (r.bestMove?.uci ?? "-") as NSString))
        }
        // Cancellation latency: stop a long search and start a new one.
        let long = engine.analyze(SearchRequest(stateID: 3, position: .standard, profile: .deep, moveTimeMilliseconds: 20_000))
        let consumer = Task { for try await _ in long {} }
        try await Task.sleep(for: .milliseconds(500))
        let t0 = now()
        _ = try await engine.bestAnalysis(SearchRequest(stateID: 4, position: .standard, profile: .fast, depth: 1))
        print(String(format: "threads=%d preempt long search → new result: %.1f ms", threads, now() - t0))
        _ = try? await consumer.value
    }
    await engine.shutdown()
}

// MARK: - perft

func runPerft() throws {
    let cases: [(String, String, Int, Int)] = [
        ("start", ChessPosition.standardFEN, 4, 197_281),
        ("kiwipete", "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 3, 97_862),
        ("pos3", "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 4, 43_238),
        ("pos4", "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 3, 9_467),
        ("pos5", "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 3, 62_379),
        ("pos6", "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 3, 89_890),
    ]
    for (name, fen, depth, expected) in cases {
        let t0 = now()
        let n = try ChessPosition(fen: fen).perft(depth)
        let ms = now() - t0
        print(String(format: "%-9@ depth %d: %8d nodes (expected %8d) %@  %.0f ms, %.0fk nodes/s",
                     name as NSString, depth, n, expected, (n == expected ? "OK" : "MISMATCH") as NSString, ms, Double(n) / ms))
    }
}

// MARK: - detect / recognize

func loadImage(_ path: String) -> (CGImage, RGBAImage) {
    guard let cg = ImageLoading.loadOriented(url: URL(fileURLWithPath: path)),
          let rgba = RGBAImage(cgImage: cg) else { fatalError("cannot read \(path)") }
    return (cg, rgba)
}

func runDetect(_ path: String) throws {
    let (cg, rgba) = loadImage(path)
    let detector = BoardDetector()
    if CommandLine.arguments.contains("--debug") { detector.diagnose(in: rgba).forEach { print($0) } }
    let t0 = now()
    let det = detector.detect(in: rgba, cgImage: cg)
    let ms = now() - t0
    if let det {
        print(String(format: "board: method=%@ confidence=%.2f support=%d pattern=%.2f  %.1f ms",
                     det.method.rawValue as NSString, det.confidence, det.latticeSupport, det.patternScore, ms))
        print("corners:", det.corners.points.map { String(format: "(%.0f, %.0f)", $0.x, $0.y) }.joined(separator: " "))
    } else {
        print(String(format: "no board found (%.1f ms)", ms))
    }
    if let out = arg("--out"), let img = OverlayRenderer.render(cg, corners: det?.corners) {
        try ImageLoading.writePNG(img, to: URL(fileURLWithPath: out))
        print("overlay → \(out)")
    }
}

func runRecognize(_ path: String) throws {
    let (cg, rgba) = loadImage(path)
    let model: RecognitionModel = arg("--model") == "nano" ? .chessqNano : .chessqLite
    let recognizer = try ChessQRecognizer(model: model)
    var input = rgba
    if model.needsBoardCrop {
        guard let det = BoardDetector().detect(in: rgba, cgImage: cg) else { fatalError("no board for Nano crop") }
        input = rgba.cropped(to: PerspectiveCorrector.pieceInclusiveCrop(corners: det.corners, imageSize: CGSize(width: rgba.width, height: rgba.height)))
    }
    _ = try recognizer.recognize(input) // warm-up
    let obs = try recognizer.recognize(input)
    let report = ConfidenceEvaluator.report(for: obs)
    print("model: \(model.displayName)  latency \(String(format: "%.1f", obs.latencyMilliseconds)) ms")
    print("placement: \(obs.argmaxPlacement.fen)")
    print(String(format: "board confidence %.3f, weakest %@ (%.2f), uncertain squares: %@", report.boardConfidence,
                 (report.weakestSquare?.name ?? "-") as NSString, report.weakestProbability,
                 report.uncertainSquares.map(\.name).joined(separator: " ") as NSString))
    if let d = obs.viewingDirection {
        let angle = atan2(Double(d.sin), Double(d.cos)) * 180 / .pi
        print(String(format: "viewing direction %.1f° → %@", angle, (abs(angle) > 100 ? "Black at bottom" : "White at bottom") as NSString))
    }
    print(obs.argmaxPlacement)
}

// MARK: - ChessReD evaluation

struct Manifest: Decodable {
    struct Record: Decodable {
        var id: Int
        var path: String
        var width: Int
        var height: Int
        var game_id: Int
        var placement: String
        var corners: [[Double]]?
    }
    var split: String
    var images: [Record]
}

struct Outcome: Codable {
    var id: Int
    var game: Int
    var detected: Bool
    var cornerErrorSquares: Double?
    var detectMs: Double
    var variants: [String: VariantOutcome]
}

struct VariantOutcome: Codable {
    var exact: Bool
    var squaresCorrect: Int
    var predicted: String
    var latencyMs: Double
    var boardConfidence: Double
    var occupancyExact: Bool
}

/// Max corner distance between two quads in units of the ground-truth
/// square size, minimised over corner labelings.
func cornerError(_ pred: BoardCorners, _ gt: [Point2]) -> Double {
    guard let gtQuad = BoardCorners(unordered: gt) else { return .infinity }
    let square = sqrt(gtQuad.area) / 8
    var best = Double.infinity
    for k in 0..<4 { best = min(best, pred.rotatedLabels(by: k).maxDisplacement(to: gtQuad)) }
    return best / square
}

func runChessReD(_ manifestPath: String) async throws {
    let root = URL(fileURLWithPath: arg("--root") ?? URL(fileURLWithPath: manifestPath).deletingLastPathComponent().path)
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
    let limit = Int(arg("--limit") ?? "") ?? manifest.images.count
    let records = Array(manifest.images.prefix(limit))
    let detector = BoardDetector()
    let lite = try? ChessQRecognizer(model: .chessqLite)
    let nano = try? ChessQRecognizer(model: .chessqNano)
    print("Machine: \(machineDescription())")
    print("Split \(manifest.split): evaluating \(records.count) images; Lite \(lite != nil ? "loaded" : "missing"), Nano \(nano != nil ? "loaded" : "missing")")

    // Warm up (first Core ML prediction includes one-time setup).
    let warm = RGBAImage(width: 64, height: 64, fill: 128)
    _ = try? lite?.recognize(warm)
    _ = try? nano?.recognize(warm)

    var outcomes: [Outcome] = []
    for (n, rec) in records.enumerated() {
        let url = root.appendingPathComponent(rec.path)
        guard let cg = ImageLoading.loadOriented(url: url), let full = RGBAImage(cgImage: cg) else {
            print("skip \(rec.path) (unreadable)")
            continue
        }
        let truth = try BoardPlacement(fen: rec.placement)
        let size = CGSize(width: full.width, height: full.height)
        let t0 = now()
        let det = detector.detect(in: full, cgImage: cg)
        let detectMs = now() - t0
        let gt = rec.corners?.map { Point2($0[0], $0[1]) }
        var outcome = Outcome(id: rec.id, game: rec.game_id, detected: det != nil,
                              cornerErrorSquares: det.flatMap { d in gt.map { cornerError(d.corners, $0) } },
                              detectMs: detectMs, variants: [:])

        func evaluate(_ name: String, _ recognizer: ChessQRecognizer?, _ input: RGBAImage?) {
            guard let recognizer, let input, let obs = try? recognizer.recognize(input) else { return }
            let pred = obs.argmaxPlacement
            let correct = Square.all.filter { pred[$0] == truth[$0] }.count
            let occExact = Square.all.allSatisfy { (pred[$0] == nil) == (truth[$0] == nil) }
            outcome.variants[name] = VariantOutcome(
                exact: correct == 64, squaresCorrect: correct, predicted: pred.fen, latencyMs: obs.latencyMilliseconds,
                boardConfidence: ConfidenceEvaluator.report(for: obs).boardConfidence, occupancyExact: occExact)
        }
        evaluate("lite-full", lite, full)
        if let gt, let gq = BoardCorners(unordered: gt) {
            evaluate("nano-gtcrop", nano, full.cropped(to: PerspectiveCorrector.pieceInclusiveCrop(corners: gq, imageSize: size)))
        }
        if let det {
            let crop = full.cropped(to: PerspectiveCorrector.pieceInclusiveCrop(corners: det.corners, imageSize: size))
            evaluate("nano-detcrop", nano, crop)
            let wide = full.cropped(to: PerspectiveCorrector.pieceInclusiveCrop(corners: det.corners, imageSize: size, sideMargin: 0.15, topMargin: 0.25))
            evaluate("lite-detcrop", lite, wide)
        }
        outcomes.append(outcome)
        if (n + 1) % 25 == 0 { print("  \(n + 1)/\(records.count)") }
        if let dir = arg("--overlays"), n < Int(arg("--overlay-count") ?? "6") ?? 6,
           let img = OverlayRenderer.render(cg, corners: det?.corners, groundTruth: gt) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? ImageLoading.writePNG(img, to: URL(fileURLWithPath: dir).appendingPathComponent("chessred-\(rec.id).png"))
        }
    }

    // Summary
    let total = outcomes.count
    let detected = outcomes.filter(\.detected).count
    let errs = outcomes.compactMap(\.cornerErrorSquares)
    let goodDet = errs.filter { $0 < 0.5 }.count
    print("\n## Board localization (\(total) images)")
    print(String(format: "found a board: %d/%d (%.1f%%)", detected, total, 100 * Double(detected) / Double(max(total, 1))))
    print(String(format: "all 4 corners within 0.5 square of ground truth: %d/%d (%.1f%%)", goodDet, total, 100 * Double(goodDet) / Double(max(total, 1))))
    print(String(format: "corner error (squares): median %.2f, p90 %.2f", percentile(errs, 0.5), percentile(errs, 0.9)))
    let dms = outcomes.map(\.detectMs)
    print(String(format: "detection time: median %.1f ms, p90 %.1f ms", percentile(dms, 0.5), percentile(dms, 0.9)))
    print("\n## Recognition")
    print("| variant | n | exact board | mean squares | occupancy exact | median ms | p90 ms |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for name in ["lite-full", "lite-detcrop", "nano-gtcrop", "nano-detcrop"] {
        let vs = outcomes.compactMap { $0.variants[name] }
        guard !vs.isEmpty else { continue }
        let exact = vs.filter(\.exact).count
        let meanSq = Double(vs.map(\.squaresCorrect).reduce(0, +)) / Double(vs.count)
        let occ = vs.filter(\.occupancyExact).count
        print(String(format: "| %@ | %d | %d (%.1f%%) | %.2f/64 | %.1f%% | %.1f | %.1f |", name as NSString, vs.count, exact,
                     100 * Double(exact) / Double(vs.count), meanSq, 100 * Double(occ) / Double(vs.count),
                     percentile(vs.map(\.latencyMs), 0.5), percentile(vs.map(\.latencyMs), 0.9)))
    }
    // Calibration: how often a confident exact-board claim is wrong.
    for name in ["lite-full", "nano-detcrop"] {
        let vs = outcomes.compactMap { $0.variants[name] }
        for threshold in [0.5, 0.8, 0.95] {
            let confident = vs.filter { $0.boardConfidence >= threshold }
            let wrong = confident.filter { !$0.exact }.count
            print(String(format: "%@ confidence ≥ %.2f: %d/%d images claimed, %d wrong (false-confirmation rate %.1f%%)",
                         name as NSString, threshold, confident.count, vs.count, wrong,
                         confident.isEmpty ? 0 : 100 * Double(wrong) / Double(confident.count)))
        }
    }
    if let out = arg("--out") {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(outcomes).write(to: URL(fileURLWithPath: out))
        print("per-image results → \(out)")
    }
}

// MARK: - main

let command = CommandLine.arguments.dropFirst().first ?? "help"
switch command {
case "engine": try await runEngine()
case "perft": try runPerft()
case "detect": try runDetect(CommandLine.arguments[2])
case "recognize": try runRecognize(CommandLine.arguments[2])
case "chessred": try await runChessReD(CommandLine.arguments[2])
default:
    print("usage: sight64-bench engine | perft | detect <image> [--out png] | recognize <image> [--model nano|lite] | chessred <manifest> --root <dir> [--limit N] [--out json] [--overlays dir]")
}
