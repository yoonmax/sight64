import Foundation

/// Cheap, model-free per-square measurements on a rectified board. Runs on
/// every frame to drive the tracker (motion, stability, change against the
/// last confirmed position) so that the expensive recogniser runs only when
/// something actually changed.
public struct OccupancyAnalyzer: Sendable {
    /// Side of the rectified grey board in pixels (8 cells per side).
    public var boardSize = 256

    public init() {}

    /// Per-cell statistics in board-view order (row-major, row 0 at the top).
    public struct Signature: Sendable {
        public var cellMeans: [Float]
        public var cellStds: [Float]
        public var cellEdges: [Float]
        /// Down-sampled 4×4 luminance patch per cell for change detection.
        public var patches: [Float]
        public var timestamp: TimeInterval
    }

    public func signature(of image: RGBAImage, corners: BoardCorners, timestamp: TimeInterval) -> Signature? {
        guard let rect = PerspectiveCorrector.rectify(image, corners: corners, size: boardSize) else { return nil }
        return signature(rectified: rect.grayscale(), timestamp: timestamp)
    }

    public func signature(rectified gray: GrayImage, timestamp: TimeInterval) -> Signature {
        let cell = gray.width / 8
        var means = [Float](repeating: 0, count: 64)
        var stds = means, edges = means
        var patches = [Float](repeating: 0, count: 64 * 16)
        let inset = cell / 6
        for row in 0..<8 {
            for col in 0..<8 {
                let k = row * 8 + col
                var s: Float = 0, s2: Float = 0, e: Float = 0, n: Float = 0
                let x0 = col * cell + inset, x1 = (col + 1) * cell - inset
                let y0 = row * cell + inset, y1 = (row + 1) * cell - inset
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let v = gray[x, y]
                        s += v; s2 += v * v; n += 1
                        if x + 1 < gray.width, y + 1 < gray.height {
                            e += abs(gray[x + 1, y] - v) + abs(gray[x, y + 1] - v)
                        }
                    }
                }
                means[k] = s / n
                stds[k] = sqrt(max(0, s2 / n - (s / n) * (s / n)))
                edges[k] = e / n
                let pc = cell / 4
                for py in 0..<4 {
                    for px in 0..<4 {
                        var ps: Float = 0
                        for y in 0..<pc { for x in 0..<pc { ps += gray[col * cell + px * pc + x, row * cell + py * pc + y] } }
                        patches[k * 16 + py * 4 + px] = ps / Float(pc * pc)
                    }
                }
            }
        }
        return Signature(cellMeans: means, cellStds: stds, cellEdges: edges, patches: patches, timestamp: timestamp)
    }

    /// Per-cell change between two signatures in 0...1 (mean absolute patch
    /// difference after removing a global brightness shift).
    public func change(from a: Signature, to b: Signature) -> [Float] {
        let globalA = a.cellMeans.reduce(0, +) / 64, globalB = b.cellMeans.reduce(0, +) / 64
        let shift = globalB - globalA
        return (0..<64).map { k in
            var d: Float = 0
            for i in 0..<16 { d += abs(b.patches[k * 16 + i] - a.patches[k * 16 + i] - shift) }
            return min(1, d / 16 / 64)
        }
    }

    /// Heuristic occupancy probability per board-view cell: pieces add
    /// texture (edges, variance) relative to empty squares of the same shade.
    public func occupancyEstimate(_ s: Signature) -> [Float] {
        var result = [Float](repeating: 0.5, count: 64)
        for parity in 0..<2 {
            let idx = (0..<64).filter { (($0 / 8) + ($0 % 8)) % 2 == parity }
            let sortedEdges = idx.map { s.cellEdges[$0] }.sorted()
            let emptyEdge = sortedEdges[sortedEdges.count / 4]
            let spread = max(1, sortedEdges[sortedEdges.count * 3 / 4] - emptyEdge)
            for k in idx {
                let z = (s.cellEdges[k] - emptyEdge) / spread
                result[k] = 1 / (1 + exp(-(z - 0.6) * 4))
            }
        }
        return result
    }
}
