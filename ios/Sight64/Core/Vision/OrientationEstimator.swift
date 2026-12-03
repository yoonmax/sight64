import Foundation

/// Decides how the canonical board (a1…h8) maps onto the board-view grid
/// seen by the camera, combining several independent cues:
///
/// * Occupancy agreement — the recogniser's canonical occupancy, rotated,
///   should match the model-free occupancy measured on the rectified board.
/// * Square colour — a1 is a dark square, which rules out two of the four
///   rotations when square shades are visible.
/// * Viewing direction — ChessQ Lite predicts the e1→e8 direction.
/// * Prior — the user's preference or the previously confirmed orientation.
///
/// The estimate is only trusted above `requiredConfidence`; otherwise the UI
/// asks the user. sight64 never silently reverses the board.
public struct OrientationEstimator: Sendable {
    public var requiredConfidence = 0.9

    public init() {}

    public struct Estimate: Sendable {
        public var orientation: BoardOrientation
        public var probabilities: [Double]  // indexed by rotation
        public var confidence: Double { probabilities[orientation.rotation] }
        public var cues: [String]
    }

    public func estimate(observation: BoardObservation, signature: OccupancyAnalyzer.Signature?,
                         analyzer: OccupancyAnalyzer = OccupancyAnalyzer(), prior: BoardOrientation? = nil) -> Estimate {
        var logits = [Double](repeating: 0, count: 4)
        var cues: [String] = []

        if let signature {
            let measured = analyzer.occupancyEstimate(signature)
            for r in 0..<4 {
                let o = BoardOrientation(rotation: r)
                var agreement = 0.0
                for row in 0..<8 {
                    for col in 0..<8 {
                        let sq = o.square(column: col, row: row)
                        let predicted = Double(observation.occupancy[sq.index])
                        let seen = Double(measured[row * 8 + col])
                        agreement += predicted * log(max(seen, 0.02)) + (1 - predicted) * log(max(1 - seen, 0.02))
                    }
                }
                logits[r] += agreement * 0.25
            }
            cues.append("occupancy")

            // Square shade: compare mean brightness of cells that would be light under each rotation.
            let flat = (0..<64).filter { signature.cellStds[$0] <= (signature.cellStds.sorted()[40]) }
            if flat.count >= 12 {
                for r in 0..<4 {
                    let o = BoardOrientation(rotation: r)
                    var light = 0.0, dark = 0.0, nl = 0.0, nd = 0.0
                    for k in flat {
                        let sq = o.square(column: k % 8, row: k / 8)
                        if sq.isLight { light += Double(signature.cellMeans[k]); nl += 1 } else { dark += Double(signature.cellMeans[k]); nd += 1 }
                    }
                    if nl > 0, nd > 0 {
                        let contrast = (light / nl - dark / nd) / 40
                        logits[r] += max(-3, min(3, contrast)) * 1.5
                    }
                }
                cues.append("square colour")
            }
        }

        if let d = observation.viewingDirection {
            // Direction e1→e8 in the image: cos = up, sin = right.
            let angle = atan2(Double(d.sin), Double(d.cos))
            // rotation 0: e8 up (0°); 1: White on the left → e8 to the right (+90°); 2: 180°; 3: −90°.
            for r in 0..<4 {
                let target = [0.0, .pi / 2, .pi, -.pi / 2][r]
                var diff = abs(angle - target)
                if diff > .pi { diff = 2 * .pi - diff }
                logits[r] += 4 * cos(diff)
            }
            cues.append("viewing direction")
        }

        if let prior {
            logits[prior.rotation] += 1.0
            cues.append("previous orientation")
        }

        let m = logits.max() ?? 0
        let exps = logits.map { exp($0 - m) }
        let z = exps.reduce(0, +)
        let probs = exps.map { $0 / z }
        let best = probs.indices.max { probs[$0] < probs[$1] } ?? 0
        return Estimate(orientation: BoardOrientation(rotation: best), probabilities: probs, cues: cues)
    }
}
