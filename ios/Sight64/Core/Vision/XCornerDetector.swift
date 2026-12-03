import Foundation

/// Detects checkerboard X-corners (the points where four squares meet) with
/// the ChESS detector — Bennett & Lasenby, "ChESS – Quick and robust
/// detection of chess-board features", CVIU 2014.
///
/// For each pixel, 16 samples on a ring are compared: an X-corner has
/// opposite ring samples of the same colour and quarter-turned samples of
/// the opposite colour. Response = SR − DR − 16·MR (sum, difference and
/// mean responses); positive values indicate corners.
public struct XCornerDetector: Sendable {
    public var radius: Int = 5
    public var nmsRadius: Int = 4
    /// Minimum response relative to the strongest corner in the frame.
    public var relativeThreshold: Float = 0.08
    public var maxCorners: Int = 400

    public init(radius: Int = 5) { self.radius = radius }

    public struct Corner: Sendable, Hashable {
        public var point: Point2
        public var response: Float
    }

    /// Ring offsets for 16 samples, approximating a circle of `radius`.
    private var ringOffsets: [(Int, Int)] {
        (0..<16).map { n in
            let a = Double(n) * .pi / 8
            return (Int((Double(radius) * cos(a)).rounded()), Int((Double(radius) * sin(a)).rounded()))
        }
    }

    public func response(_ image: GrayImage) -> GrayImage {
        let w = image.width, h = image.height
        var out = [Float](repeating: 0, count: w * h)
        let ring = ringOffsets.map { $0.1 * w + $0.0 }
        let r = radius + 1
        guard w > 2 * r, h > 2 * r else { return GrayImage(width: w, height: h, values: out) }
        image.values.withUnsafeBufferPointer { v in
            out.withUnsafeMutableBufferPointer { o in
                var s = [Float](repeating: 0, count: 16)
                for y in r..<(h - r) {
                    for x in r..<(w - r) {
                        let c = y * w + x
                        var mean: Float = 0
                        for n in 0..<16 {
                            s[n] = v[c + ring[n]]
                            mean += s[n]
                        }
                        mean /= 16
                        var sr: Float = 0
                        for n in 0..<4 { sr += abs((s[n] + s[n + 8]) - (s[n + 4] + s[n + 12])) }
                        var dr: Float = 0
                        for n in 0..<8 { dr += abs(s[n] - s[n + 8]) }
                        let local = (v[c] + v[c - 1] + v[c + 1] + v[c - w] + v[c + w]) / 5
                        let mr = abs(mean - local)
                        o[c] = max(0, sr - dr - 16 * mr)
                    }
                }
            }
        }
        return GrayImage(width: w, height: h, values: out)
    }

    /// Detects corners with non-maximum suppression and sub-pixel refinement.
    public func detect(_ image: GrayImage) -> [Corner] {
        let resp = response(image)
        let w = resp.width, h = resp.height
        guard let maxR = resp.values.max(), maxR > 0 else { return [] }
        let threshold = maxR * relativeThreshold
        var corners: [Corner] = []
        let n = nmsRadius
        resp.values.withUnsafeBufferPointer { v in
            for y in n..<(h - n) {
                for x in n..<(w - n) {
                    let c = v[y * w + x]
                    guard c > threshold else { continue }
                    var isMax = true
                    outer: for dy in -n...n {
                        for dx in -n...n where dx != 0 || dy != 0 {
                            let o = v[(y + dy) * w + x + dx]
                            if o > c || (o == c && (dy < 0 || (dy == 0 && dx < 0))) { isMax = false; break outer }
                        }
                    }
                    guard isMax else { continue }
                    // Parabolic sub-pixel refinement.
                    let l = v[y * w + x - 1], r = v[y * w + x + 1]
                    let t = v[(y - 1) * w + x], b = v[(y + 1) * w + x]
                    let dxs = (l - r) / (2 * (l - 2 * c + r))
                    let dys = (t - b) / (2 * (t - 2 * c + b))
                    let ox = dxs.isFinite ? Double(max(-0.5, min(0.5, dxs))) : 0
                    let oy = dys.isFinite ? Double(max(-0.5, min(0.5, dys))) : 0
                    corners.append(Corner(point: Point2(Double(x) + 0.5 + ox, Double(y) + 0.5 + oy), response: c))
                }
            }
        }
        corners.sort { $0.response > $1.response }
        return Array(corners.prefix(maxCorners))
    }
}
