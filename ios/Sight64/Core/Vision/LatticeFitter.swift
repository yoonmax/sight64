import Foundation
import simd

/// Deterministic RNG so detection is reproducible frame to frame and in tests.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Fits a projective integer lattice to detected X-corners with RANSAC.
///
/// A hypothesis is seeded from a corner, two neighbours and the predicted
/// fourth corner of their parallelogram, then grown by repeatedly assigning
/// every detected corner to its nearest lattice node and re-estimating the
/// homography. The result maps lattice coordinates (i, j) to image pixels.
public struct LatticeFitter: Sendable {
    public var iterations = 300
    public var neighbourCount = 8
    /// Inlier tolerance as a fraction of the local lattice step.
    public var tolerance = 0.22
    public var maxIndex = 9

    public init() {}

    public struct Lattice: Sendable {
        /// Lattice (i, j) → image pixels.
        public var homography: Homography
        /// Matched corners keyed by lattice coordinate.
        public var nodes: [LatticeIndex: Point2]
        public var inlierCount: Int { nodes.count }
        public var iRange: ClosedRange<Int> { (nodes.keys.map(\.i).min() ?? 0)...(nodes.keys.map(\.i).max() ?? 0) }
        public var jRange: ClosedRange<Int> { (nodes.keys.map(\.j).min() ?? 0)...(nodes.keys.map(\.j).max() ?? 0) }
    }

    public struct LatticeIndex: Hashable, Sendable {
        public var i: Int
        public var j: Int
    }

    public func fit(_ corners: [Point2], seed: UInt64 = 0x5167_6834) -> Lattice? {
        guard corners.count >= 9 else { return nil }
        var rng = SplitMix64(seed: seed)
        let neighbours = corners.map { p in
            corners.indices.sorted { simd_length_squared(corners[$0] - p) < simd_length_squared(corners[$1] - p) }
                .dropFirst().prefix(neighbourCount).map { $0 }
        }
        var best: Lattice?
        for _ in 0..<iterations {
            let ai = Int.random(in: 0..<corners.count, using: &rng)
            let nb = neighbours[ai]
            guard nb.count >= 3 else { continue }
            // b: one of the two nearest neighbours; c: the nearest neighbour not
            // collinear with a→b (so the basis follows the board axes, not a diagonal).
            let bi = nb[Int.random(in: 0..<min(2, nb.count), using: &rng)]
            let a = corners[ai], b = corners[bi]
            let e1 = b - a
            guard let ci = nb.first(where: { idx in
                guard idx != bi else { return false }
                let d = corners[idx] - a
                return abs(simd_dot(d, e1)) / (simd_length(d) * simd_length(e1) + 1e-9) < 0.7
            }) else { continue }
            let c = corners[ci]
            let e2 = c - a
            let l1 = simd_length(e1), l2 = simd_length(e2)
            guard l1 > 4, l2 > 4, max(l1, l2) / min(l1, l2) < 2.2 else { continue }
            let cosine = abs(simd_dot(e1, e2)) / (l1 * l2)
            guard cosine < 0.75 else { continue }
            let predicted = a + e1 + e2
            let tol = tolerance * min(l1, l2) * 1.5
            guard let di = nearest(to: predicted, in: corners, within: tol) else { continue }
            guard var h = Homography.estimate(
                from: [Point2(0, 0), Point2(1, 0), Point2(0, 1), Point2(1, 1)],
                to: [a, b, c, corners[di]]) else { continue }
            var nodes: [LatticeIndex: Point2] = [:]
            // Grow until the support stops increasing: each refit extrapolates
            // further, which matters under strong perspective.
            var previousCount = 0
            for _ in 0..<12 {
                nodes = assign(corners, homography: h)
                guard nodes.count >= 4, nodes.count > previousCount,
                      let refined = Homography.estimate(
                        from: nodes.keys.map { Point2(Double($0.i), Double($0.j)) },
                        to: nodes.keys.map { nodes[$0]! }) else { break }
                previousCount = nodes.count
                h = refined
            }
            nodes = assign(corners, homography: h)
            if nodes.count > (best?.inlierCount ?? 8) {
                best = Lattice(homography: h, nodes: nodes)
            }
        }
        return best.map(reduced).map(recentred)
    }

    /// Gauss-reduces the lattice basis at the lattice centre so that grid
    /// axes follow the shortest, most orthogonal directions (board files and
    /// ranks) rather than a sheared combination of them.
    private func reduced(_ l: Lattice) -> Lattice {
        let keys = Array(l.nodes.keys)
        let ci = Double(keys.map(\.i).reduce(0, +)) / Double(max(keys.count, 1))
        let cj = Double(keys.map(\.j).reduce(0, +)) / Double(max(keys.count, 1))
        let h = l.homography
        let o = h.apply(Point2(ci, cj))
        var u = h.apply(Point2(ci + 1, cj)) - o
        var v = h.apply(Point2(ci, cj + 1)) - o
        // Columns of m express the new basis in old lattice units.
        var mu = (1, 0), mv = (0, 1)
        for _ in 0..<10 {
            if simd_length_squared(v) < simd_length_squared(u) { swap(&u, &v); swap(&mu, &mv) }
            let k = Int((simd_dot(u, v) / simd_length_squared(u)).rounded())
            if k == 0 { break }
            v -= Double(k) * u
            mv = (mv.0 - k * mu.0, mv.1 - k * mu.1)
        }
        let det = mu.0 * mv.1 - mv.0 * mu.1
        guard abs(det) == 1, mu != (1, 0) || mv != (0, 1) else { return l }
        // old = M * new  →  H' = H * M
        let m = Homography(matrix: [Double(mu.0), Double(mv.0), 0, Double(mu.1), Double(mv.1), 0, 0, 0, 1])
        var nodes: [LatticeIndex: Point2] = [:]
        for (k, p) in l.nodes {
            // new = M^-1 * old, with M^-1 = (1/det) [[mv.1, -mv.0], [-mu.1, mu.0]]
            let ni = (mv.1 * k.i - mv.0 * k.j) * det
            let nj = (-mu.1 * k.i + mu.0 * k.j) * det
            nodes[LatticeIndex(i: ni, j: nj)] = p
        }
        return Lattice(homography: h.multiplied(by: m), nodes: nodes)
    }

    private func nearest(to p: Point2, in corners: [Point2], within tol: Double) -> Int? {
        var bestIndex: Int?
        var bestDist = tol * tol
        for (i, c) in corners.enumerated() {
            let d = simd_length_squared(c - p)
            if d < bestDist { bestDist = d; bestIndex = i }
        }
        return bestIndex
    }

    private func assign(_ corners: [Point2], homography h: Homography) -> [LatticeIndex: Point2] {
        guard let inv = h.inverse else { return [:] }
        var nodes: [LatticeIndex: (Point2, Double)] = [:]
        for p in corners {
            let g = inv.apply(p)
            guard g.x.isFinite, g.y.isFinite else { continue }
            let i = Int(g.x.rounded()), j = Int(g.y.rounded())
            guard abs(i) <= maxIndex, abs(j) <= maxIndex else { continue }
            let node = h.apply(Point2(Double(i), Double(j)))
            let step = min(simd_length(h.apply(Point2(Double(i + 1), Double(j))) - node),
                           simd_length(h.apply(Point2(Double(i), Double(j + 1))) - node))
            let residual = simd_length(node - p)
            guard step.isFinite, step > 3, residual < tolerance * step else { continue }
            let key = LatticeIndex(i: i, j: j)
            if let existing = nodes[key], existing.1 <= residual { continue }
            nodes[key] = (p, residual)
        }
        return nodes.mapValues(\.0)
    }

    /// Shifts lattice coordinates so the smallest matched index is 0.
    private func recentred(_ l: Lattice) -> Lattice {
        let di = l.iRange.lowerBound, dj = l.jRange.lowerBound
        let shift = Homography(matrix: [1, 0, Double(di), 0, 1, Double(dj), 0, 0, 1])
        var nodes: [LatticeIndex: Point2] = [:]
        for (k, v) in l.nodes { nodes[LatticeIndex(i: k.i - di, j: k.j - dj)] = v }
        return Lattice(homography: l.homography.multiplied(by: shift), nodes: nodes)
    }
}
