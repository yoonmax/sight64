import CoreGraphics
import Foundation
import simd

public typealias Point2 = SIMD2<Double>

/// A 3×3 planar homography mapping source points to destination points.
public struct Homography: Sendable, Hashable, Codable {
    /// Row-major 3×3 matrix.
    public var m: [Double]

    public init(matrix: [Double]) {
        precondition(matrix.count == 9)
        m = matrix
    }

    public static let identity = Homography(matrix: [1, 0, 0, 0, 1, 0, 0, 0, 1])

    public func apply(_ p: Point2) -> Point2 {
        let x = m[0] * p.x + m[1] * p.y + m[2]
        let y = m[3] * p.x + m[4] * p.y + m[5]
        let w = m[6] * p.x + m[7] * p.y + m[8]
        return Point2(x / w, y / w)
    }

    public var inverse: Homography? {
        let a = m
        let det = a[0] * (a[4] * a[8] - a[5] * a[7]) - a[1] * (a[3] * a[8] - a[5] * a[6]) + a[2] * (a[3] * a[7] - a[4] * a[6])
        guard abs(det) > 1e-12 else { return nil }
        let inv = [
            (a[4] * a[8] - a[5] * a[7]) / det, (a[2] * a[7] - a[1] * a[8]) / det, (a[1] * a[5] - a[2] * a[4]) / det,
            (a[5] * a[6] - a[3] * a[8]) / det, (a[0] * a[8] - a[2] * a[6]) / det, (a[2] * a[3] - a[0] * a[5]) / det,
            (a[3] * a[7] - a[4] * a[6]) / det, (a[1] * a[6] - a[0] * a[7]) / det, (a[0] * a[4] - a[1] * a[3]) / det,
        ]
        return Homography(matrix: inv)
    }

    /// Direct linear transform from ≥4 correspondences (least squares,
    /// with Hartley normalisation for numerical stability).
    public static func estimate(from source: [Point2], to destination: [Point2]) -> Homography? {
        guard source.count == destination.count, source.count >= 4 else { return nil }
        guard let (ts, ns) = normalization(source), let (td, nd) = normalization(destination) else { return nil }
        // Solve A h = 0 with h33 = 1 → 8 unknowns, normal equations.
        var ata = [Double](repeating: 0, count: 64)
        var atb = [Double](repeating: 0, count: 8)
        for (s, d) in zip(ns, nd) {
            let rows: [([Double], Double)] = [
                ([s.x, s.y, 1, 0, 0, 0, -d.x * s.x, -d.x * s.y], d.x),
                ([0, 0, 0, s.x, s.y, 1, -d.y * s.x, -d.y * s.y], d.y),
            ]
            for (r, b) in rows {
                for i in 0..<8 {
                    atb[i] += r[i] * b
                    for j in 0..<8 { ata[i * 8 + j] += r[i] * r[j] }
                }
            }
        }
        guard let h = solveLinear(ata, atb, n: 8) else { return nil }
        let hn = Homography(matrix: h + [1])
        // Denormalise: H = Td^-1 * Hn * Ts
        guard let tdInv = td.inverse else { return nil }
        return tdInv.multiplied(by: hn).multiplied(by: ts).normalized()
    }

    func multiplied(by o: Homography) -> Homography {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[i * 3 + j] += m[i * 3 + k] * o.m[k * 3 + j] } } }
        return Homography(matrix: r)
    }

    func normalized() -> Homography {
        guard abs(m[8]) > 1e-12 else { return self }
        return Homography(matrix: m.map { $0 / m[8] })
    }

    private static func normalization(_ pts: [Point2]) -> (Homography, [Point2])? {
        let c = pts.reduce(Point2.zero, +) / Double(pts.count)
        let meanDist = pts.map { simd_length($0 - c) }.reduce(0, +) / Double(pts.count)
        guard meanDist > 1e-9 else { return nil }
        let s = sqrt(2) / meanDist
        let t = Homography(matrix: [s, 0, -s * c.x, 0, s, -s * c.y, 0, 0, 1])
        return (t, pts.map { ($0 - c) * s })
    }

    /// Gaussian elimination with partial pivoting.
    static func solveLinear(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        var a = a, b = b
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<n where abs(a[r * n + col]) > abs(a[pivot * n + col]) { pivot = r }
            guard abs(a[pivot * n + col]) > 1e-14 else { return nil }
            if pivot != col {
                for k in 0..<n { a.swapAt(col * n + k, pivot * n + k) }
                b.swapAt(col, pivot)
            }
            for r in 0..<n where r != col {
                let f = a[r * n + col] / a[col * n + col]
                if f == 0 { continue }
                for k in col..<n { a[r * n + k] -= f * a[col * n + k] }
                b[r] -= f * b[col]
            }
        }
        return (0..<n).map { b[$0] / a[$0 * n + $0] }
    }
}

/// The board's four outer corners in image pixel coordinates (top-left
/// origin), ordered clockwise starting from the corner nearest the image's
/// top-left: topLeft, topRight, bottomRight, bottomLeft.
///
/// "Board view" coordinates: (u, v) in 0...8, u to the right along
/// topLeft→topRight, v downward along topLeft→bottomLeft. Which chess square
/// sits in each board-view cell depends on `BoardOrientation`.
public struct BoardCorners: Sendable, Hashable, Codable {
    public var topLeft: Point2
    public var topRight: Point2
    public var bottomRight: Point2
    public var bottomLeft: Point2

    public init(topLeft: Point2, topRight: Point2, bottomRight: Point2, bottomLeft: Point2) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// Orders four arbitrary points clockwise from the top-left-most one.
    public init?(unordered points: [Point2]) {
        guard points.count == 4 else { return nil }
        let c = points.reduce(Point2.zero, +) / 4
        // Sort by angle around the centroid (image y points down → clockwise).
        let sorted = points.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }
        // Start from the point with the smallest x + y.
        guard let start = sorted.indices.min(by: { sorted[$0].x + sorted[$0].y < sorted[$1].x + sorted[$1].y }) else { return nil }
        let r = (0..<4).map { sorted[(start + $0) % 4] }
        self.init(topLeft: r[0], topRight: r[1], bottomRight: r[2], bottomLeft: r[3])
        guard isConvex else { return nil }
    }

    public var points: [Point2] { [topLeft, topRight, bottomRight, bottomLeft] }

    public var isConvex: Bool {
        let p = points
        var sign = 0.0
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if abs(cross) < 1e-9 { return false }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
        }
        return true
    }

    public var area: Double {
        let p = points
        var s = 0.0
        for i in 0..<4 { s += p[i].x * p[(i + 1) % 4].y - p[(i + 1) % 4].x * p[i].y }
        return abs(s) / 2
    }

    public var boundingBox: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Homography from board-view coordinates (0...8 × 0...8) to image pixels.
    public var boardToImage: Homography? {
        Homography.estimate(
            from: [Point2(0, 0), Point2(8, 0), Point2(8, 8), Point2(0, 8)],
            to: points)
    }

    public func scaled(x sx: Double, y sy: Double) -> BoardCorners {
        func s(_ p: Point2) -> Point2 { Point2(p.x * sx, p.y * sy) }
        return BoardCorners(topLeft: s(topLeft), topRight: s(topRight), bottomRight: s(bottomRight), bottomLeft: s(bottomLeft))
    }

    /// Largest corner displacement between two quads, in pixels.
    public func maxDisplacement(to other: BoardCorners) -> Double {
        zip(points, other.points).map { simd_length($0 - $1) }.max() ?? .infinity
    }

    /// Cyclically re-labels corners so that `points[k]` becomes topLeft.
    public func rotatedLabels(by k: Int) -> BoardCorners {
        let p = points
        let r = (0..<4).map { p[($0 + k) % 4] }
        return BoardCorners(topLeft: r[0], topRight: r[1], bottomRight: r[2], bottomLeft: r[3])
    }
}

/// Which way the physical board is turned relative to the board-view grid.
/// `rotation` = number of 90° clockwise turns from "White at the bottom".
public struct BoardOrientation: Sendable, Hashable, Codable, CustomStringConvertible {
    public var rotation: Int

    public init(rotation: Int) { self.rotation = ((rotation % 4) + 4) % 4 }

    public static let whiteAtBottom = BoardOrientation(rotation: 0)
    public static let blackAtBottom = BoardOrientation(rotation: 2)
    public static let all = (0..<4).map(BoardOrientation.init)

    /// Chess square shown in board-view cell (column, row), row 0 at the top.
    public func square(column: Int, row: Int) -> Square {
        switch rotation {
        case 0: Square(file: column, rank: 7 - row)        // White at bottom
        case 1: Square(file: row, rank: column)             // White on the left
        case 2: Square(file: 7 - column, rank: row)         // Black at bottom
        default: Square(file: 7 - row, rank: 7 - column)    // White on the right
        }
    }

    /// Board-view cell (column, row) of a chess square.
    public func cell(of square: Square) -> (column: Int, row: Int) {
        for row in 0..<8 { for col in 0..<8 where self.square(column: col, row: row) == square { return (col, row) } }
        return (0, 0)
    }

    public var description: String {
        switch rotation {
        case 0: "White at bottom"
        case 1: "White on left"
        case 2: "Black at bottom"
        default: "White on right"
        }
    }

    public func rotated(by quarterTurns: Int) -> BoardOrientation { BoardOrientation(rotation: rotation + quarterTurns) }
}
