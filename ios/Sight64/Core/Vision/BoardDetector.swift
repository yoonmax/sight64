import CoreGraphics
import Foundation
import simd
@preconcurrency import Vision

public enum BoardDetectionMethod: String, Sendable, Codable {
    case lattice, rectangle, tracked, manual
}

public struct BoardDetection: Sendable {
    /// Outer board corners in the analysed image's pixel coordinates.
    public var corners: BoardCorners
    /// 0...1 combined geometric confidence.
    public var confidence: Double
    public var method: BoardDetectionMethod
    public var latticeSupport: Int
    public var patternScore: Double
    public var imageSize: CGSize
}

/// Locates a chessboard in an image without assuming a top-down view.
///
/// 1. X-corners are detected with ChESS and a projective lattice is fitted.
/// 2. Because pieces hide the outer rows of corners, every placement of the
///    7×7 inner-corner window consistent with the visible lattice becomes a
///    candidate board; Apple Vision rectangles add further candidates.
/// 3. Each candidate is rectified and scored on lattice support, light/dark
///    square alternation inside the board, and *absence* of alternation just
///    outside it. The best candidate wins.
public struct BoardDetector: Sendable {
    public var workingDimension = 640
    public var useVisionRectangles = true
    public var corners = XCornerDetector()
    public var fitter = LatticeFitter()

    public init() {}

    public func detect(in image: RGBAImage, cgImage: CGImage? = nil, previous: BoardCorners? = nil) -> BoardDetection? {
        let scale = min(1, Double(workingDimension) / Double(max(image.width, image.height)))
        let factor = max(1, Int((1 / scale).rounded(.down)))
        let gray = image.grayscale().downsampled(by: factor)
        let workScale = Double(factor)
        let blurred = gray.blurred(sigma: 1.0)

        var candidates: [(BoardCorners, BoardDetectionMethod)] = []

        // Adapt the ChESS ring radius to the apparent square size.
        var latticeResult: LatticeFitter.Lattice?
        for radius in [5, 3, 7] {
            var det = corners
            det.radius = radius
            det.nmsRadius = max(3, radius - 1)
            let pts = det.detect(blurred).map(\.point)
            if let lattice = fitter.fit(pts), lattice.inlierCount >= 10,
               lattice.inlierCount > (latticeResult?.inlierCount ?? 0) {
                latticeResult = lattice
                if lattice.inlierCount >= 45 { break }
            }
        }
        if let lattice = latticeResult {
            latticeResult = Self.deshear(lattice, gray: blurred)
            candidates += Self.windowCandidates(for: latticeResult!).map { ($0, .lattice) }
        }
        if useVisionRectangles, let cg = cgImage {
            candidates += Self.visionRectangles(cg).map { $0.scaled(x: Double(gray.width), y: Double(gray.height)) }
                .map { ($0, .rectangle) }
        }
        if let previous {
            candidates.append((previous.scaled(x: 1 / workScale, y: 1 / workScale), .tracked))
        }
        guard !candidates.isEmpty else { return nil }

        let scorer = BoardHypothesisScorer(gray: gray, latticeNodes: latticeResult.map { Array($0.nodes.values) } ?? [])
        var best: (BoardCorners, BoardDetectionMethod, BoardHypothesisScorer.Score)?
        for (quad, method) in candidates {
            guard quad.isConvex, quad.area > Double(gray.width * gray.height) * 0.01 else { continue }
            // Corners may sit slightly outside the frame, but not far beyond it.
            let mx = Double(gray.width) * 0.12, my = Double(gray.height) * 0.12
            guard quad.points.allSatisfy({ $0.x > -mx && $0.y > -my && $0.x < Double(gray.width) + mx && $0.y < Double(gray.height) + my })
            else { continue }
            let s = scorer.score(quad)
            if s.total > (best?.2.total ?? -.infinity) { best = (quad, method, s) }
        }
        guard let (quad, method, score) = best, score.total > 0.15 else { return nil }
        return BoardDetection(
            corners: quad.scaled(x: workScale, y: workScale),
            confidence: score.confidence,
            method: method,
            latticeSupport: score.latticeSupport,
            patternScore: score.pattern,
            imageSize: CGSize(width: image.width, height: image.height))
    }

    /// Chooses, among unimodular shears of the lattice basis, the one whose
    /// cells alternate light/dark — only the true file/rank axes do. Gauss
    /// reduction alone can keep a diagonal axis under strong perspective.
    static func deshear(_ lattice: LatticeFitter.Lattice, gray: GrayImage) -> LatticeFitter.Lattice {
        let shears: [(Int, Int, Int, Int)] = [
            (1, 0, 0, 1), (1, 1, 0, 1), (1, -1, 0, 1), (1, 0, 1, 1), (1, 0, -1, 1),
            (2, 1, 1, 1), (1, 1, 1, 2), (2, -1, -1, 1), (1, -1, -1, 2),
        ]
        var best = lattice
        var bestScore = -Double.infinity
        for (a, b, c, d) in shears {
            // M maps new coords → old: old = M · new, M = [[a, b], [c, d]], det = ±1.
            let det = a * d - b * c
            guard abs(det) == 1 else { continue }
            let m = Homography(matrix: [Double(a), Double(b), 0, Double(c), Double(d), 0, 0, 0, 1])
            let h = lattice.homography.multiplied(by: m)
            var nodes: [LatticeFitter.LatticeIndex: Point2] = [:]
            for (k, p) in lattice.nodes {
                nodes[LatticeFitter.LatticeIndex(i: (d * k.i - b * k.j) * det, j: (-c * k.i + a * k.j) * det)] = p
            }
            let candidate = LatticeFitter.Lattice(homography: h, nodes: nodes)
            let score = cellAlternation(candidate, gray: gray)
            if score > bestScore { bestScore = score; best = candidate }
        }
        // Re-centre so the smallest index is 0.
        let di = best.iRange.lowerBound, dj = best.jRange.lowerBound
        let shift = Homography(matrix: [1, 0, Double(di), 0, 1, Double(dj), 0, 0, 1])
        var nodes: [LatticeFitter.LatticeIndex: Point2] = [:]
        for (k, v) in best.nodes { nodes[LatticeFitter.LatticeIndex(i: k.i - di, j: k.j - dj)] = v }
        return LatticeFitter.Lattice(homography: best.homography.multiplied(by: shift), nodes: nodes)
    }

    /// |correlation| between cell-centre brightness and checker parity over
    /// the lattice's bounding box.
    static func cellAlternation(_ l: LatticeFitter.Lattice, gray: GrayImage) -> Double {
        var xs: [Double] = [], ys: [Double] = []
        for i in l.iRange.lowerBound..<max(l.iRange.lowerBound + 1, l.iRange.upperBound) {
            for j in l.jRange.lowerBound..<max(l.jRange.lowerBound + 1, l.jRange.upperBound) {
                var sum = 0.0, n = 0.0
                for (du, dv) in [(0.5, 0.5), (0.35, 0.35), (0.65, 0.35), (0.35, 0.65), (0.65, 0.65)] {
                    let p = l.homography.apply(Point2(Double(i) + du, Double(j) + dv))
                    let x = Int(p.x), y = Int(p.y)
                    guard x >= 0, y >= 0, x < gray.width, y < gray.height else { continue }
                    sum += Double(gray[x, y]); n += 1
                }
                guard n >= 3 else { continue }
                xs.append(sum / n)
                ys.append((i + j) % 2 == 0 ? 1 : -1)
            }
        }
        guard xs.count >= 6 else { return 0 }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
        guard sxx > 1e-6, syy > 1e-6 else { return 0 }
        return abs(sxy / sqrt(sxx * syy))
    }

    /// Every 8×8 board placement consistent with the visible lattice.
    static func windowCandidates(for lattice: LatticeFitter.Lattice) -> [BoardCorners] {
        let iSpan = lattice.iRange.upperBound, jSpan = lattice.jRange.upperBound
        // Inner corners span 0...6 per axis; outer corners sit one step beyond.
        func offsets(_ span: Int) -> [Int] {
            span <= 6 ? Array((span - 6)...0) : Array(0...(span - 6))
        }
        var result: [BoardCorners] = []
        for oi in offsets(iSpan) {
            for oj in offsets(jSpan) {
                let h = lattice.homography
                let pts = [(oi - 1, oj - 1), (oi + 7, oj - 1), (oi + 7, oj + 7), (oi - 1, oj + 7)]
                    .map { h.apply(Point2(Double($0.0), Double($0.1))) }
                guard pts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
                      let quad = BoardCorners(unordered: pts) else { continue }
                result.append(quad)
            }
        }
        return result
    }

    /// Normalised quads (0...1, top-left origin) from Apple Vision.
    static func visionRectangles(_ image: CGImage) -> [BoardCorners] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.25
        request.maximumAspectRatio = 1
        request.minimumSize = 0.15
        request.quadratureTolerance = 40
        request.maximumObservations = 6
        request.minimumConfidence = 0.3
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { r in
            // Vision uses a bottom-left origin.
            let pts = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { Point2(Double($0.x), 1 - Double($0.y)) }
            return BoardCorners(unordered: pts)
        }
    }
}

/// Scores how well a quadrilateral matches a real chessboard.
struct BoardHypothesisScorer {
    let gray: GrayImage
    let latticeNodes: [Point2]

    struct Score {
        var total: Double
        var pattern: Double
        var outsidePattern: Double
        var latticeSupport: Int
        var confidence: Double
    }

    func score(_ quad: BoardCorners) -> Score {
        guard let h = quad.boardToImage else { return Score(total: -1, pattern: 0, outsidePattern: 0, latticeSupport: 0, confidence: 0) }
        // Cell statistics for a 10×10 grid: the board plus a one-square ring.
        var means = [[Double]](repeating: [Double](repeating: .nan, count: 10), count: 10)
        var stds = means
        for r in 0..<10 {
            for c in 0..<10 {
                var sum = 0.0, sumSq = 0.0, n = 0.0
                for sy in 0..<5 {
                    for sx in 0..<5 {
                        let u = Double(c - 1) + 0.25 + Double(sx) * 0.125
                        let v = Double(r - 1) + 0.25 + Double(sy) * 0.125
                        let p = h.apply(Point2(u, v))
                        let x = Int(p.x), y = Int(p.y)
                        guard x >= 0, y >= 0, x < gray.width, y < gray.height else { continue }
                        let val = Double(gray[x, y])
                        sum += val; sumSq += val * val; n += 1
                    }
                }
                if n >= 12 {
                    means[r][c] = sum / n
                    stds[r][c] = sqrt(max(0, sumSq / n - (sum / n) * (sum / n)))
                }
            }
        }
        let inside = alternation(means: means, stds: stds, cells: (1...8).flatMap { r in (1...8).map { (r, $0) } })
        var ring: [(Int, Int)] = []
        for r in 0..<10 {
            for c in 0..<10 where r == 0 || r == 9 || c == 0 || c == 9 { ring.append((r, c)) }
        }
        let outside = alternation(means: means, stds: stds, cells: ring)

        // Lattice support: inner corners that coincide with detected X-corners.
        var support = 0
        if !latticeNodes.isEmpty {
            let step = sqrt(quad.area) / 8
            let tol2 = (0.2 * step) * (0.2 * step)
            for i in 1...7 {
                for j in 1...7 {
                    let p = h.apply(Point2(Double(i), Double(j)))
                    if latticeNodes.contains(where: { simd_length_squared($0 - p) < tol2 }) { support += 1 }
                }
            }
        }
        // Board-edge corners (index 0 or 8) are often visible where squares meet
        // the border; lattice corners just *beyond* the window mean the window
        // is misplaced by a square.
        var edgeSupport = 0
        var outsideSupport = 0
        if !latticeNodes.isEmpty, let inv = h.inverse {
            for node in latticeNodes {
                let g = inv.apply(node)
                let gx = g.x.rounded(), gy = g.y.rounded()
                guard abs(g.x - gx) < 0.25, abs(g.y - gy) < 0.25 else { continue }
                let inX = gx >= 0 && gx <= 8, inY = gy >= 0 && gy <= 8
                if inX && inY {
                    if gx == 0 || gx == 8 || gy == 0 || gy == 8 { edgeSupport += 1 }
                } else if gx >= -2 && gx <= 10 && gy >= -2 && gy <= 10 {
                    outsideSupport += 1
                }
            }
        }
        let supportScore = Double(support) / 49
        let total = inside - 0.8 * max(0, outside) + 0.9 * supportScore + 0.3 * Double(edgeSupport) / 32
            - 0.04 * Double(outsideSupport)
        let confidence = 1 / (1 + exp(-(total - 0.55) * 8))
        return Score(total: total, pattern: inside, outsidePattern: outside, latticeSupport: support, confidence: confidence)
    }

    /// Correlation between cell brightness and the checker parity, using only
    /// the flatter (probably empty) cells in the set.
    private func alternation(means: [[Double]], stds: [[Double]], cells: [(Int, Int)]) -> Double {
        let valid = cells.filter { !means[$0.0][$0.1].isNaN }
        guard valid.count >= 6 else { return 0 }
        let sortedStd = valid.map { stds[$0.0][$0.1] }.sorted()
        let cutoff = sortedStd[min(sortedStd.count - 1, Int(Double(sortedStd.count) * 0.6))]
        let flat = valid.filter { stds[$0.0][$0.1] <= cutoff }
        guard flat.count >= 6 else { return 0 }
        let xs = flat.map { means[$0.0][$0.1] }
        let ys = flat.map { Double(($0.0 + $0.1) % 2 == 0 ? 1 : -1) }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
        guard sxx > 1e-6, syy > 1e-6 else { return 0 }
        return abs(sxy / sqrt(sxx * syy))
    }
}

extension BoardDetector {
    /// Developer diagnostics: what each stage found.
    public func diagnose(in image: RGBAImage) -> [String] {
        var out: [String] = []
        let scale = min(1, Double(workingDimension) / Double(max(image.width, image.height)))
        let factor = max(1, Int((1 / scale).rounded(.down)))
        let gray = image.grayscale().downsampled(by: factor).blurred(sigma: 1.0)
        out.append("working \(gray.width)x\(gray.height) factor \(factor)")
        for radius in [3, 5, 7] {
            var det = corners
            det.radius = radius
            det.nmsRadius = max(3, radius - 1)
            let pts = det.detect(gray).map(\.point)
            let lattice = fitter.fit(pts).map { Self.deshear($0, gray: gray) }
            out.append("r=\(radius): \(pts.count) corners; lattice inliers \(lattice?.inlierCount ?? 0) i\(lattice.map { "\($0.iRange)" } ?? "-") j\(lattice.map { "\($0.jRange)" } ?? "-")")
            if let l = lattice {
                let scorer = BoardHypothesisScorer(gray: gray, latticeNodes: Array(l.nodes.values))
                for q in Self.windowCandidates(for: l) {
                    let s = scorer.score(q)
                    out.append(String(format: "   window total %.2f pattern %.2f outside %.2f support %d", s.total, s.pattern, s.outsidePattern, s.latticeSupport))
                }
            }
        }
        return out
    }
}
