import CoreGraphics
import Foundation

/// Produces top-down views and model crops from a detected board.
public enum PerspectiveCorrector {
    /// Warps the board into a square top-down image of `size`×`size` pixels.
    /// `margin` adds that many squares of context around the board.
    public static func rectify(_ image: RGBAImage, corners: BoardCorners, size: Int, margin: Double = 0) -> RGBAImage? {
        guard let h = corners.boardToImage else { return nil }
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let span = 8 + 2 * margin
        let scale = span / Double(size)
        for y in 0..<size {
            for x in 0..<size {
                let u = (Double(x) + 0.5) * scale - margin
                let v = (Double(y) + 0.5) * scale - margin
                let p = h.apply(Point2(u, v))
                let i = (y * size + x) * 4
                guard p.x >= 0, p.y >= 0, p.x < Double(image.width), p.y < Double(image.height) else {
                    out[i + 3] = 255
                    continue
                }
                let (r, g, b) = image.sample(p.x, p.y)
                out[i] = UInt8(clamping: Int(r.rounded()))
                out[i + 1] = UInt8(clamping: Int(g.rounded()))
                out[i + 2] = UInt8(clamping: Int(b.rounded()))
                out[i + 3] = 255
            }
        }
        return RGBAImage(width: size, height: size, pixels: out)
    }

    /// Axis-aligned crop that contains every square plus the tops of the
    /// pieces standing on the far rank — the "tight board crop" ChessQ Nano
    /// expects. Pieces extend upward in the image, so more margin is added on
    /// top than elsewhere.
    public static func pieceInclusiveCrop(corners: BoardCorners, imageSize: CGSize,
                                          sideMargin: Double = 0.03, topMargin: Double = 0.12) -> CGRect {
        let box = corners.boundingBox
        let dx = box.width * sideMargin
        let top = box.height * topMargin
        var rect = CGRect(x: box.minX - dx, y: box.minY - top, width: box.width + 2 * dx, height: box.height + top + dx)
        rect = rect.intersection(CGRect(origin: .zero, size: imageSize))
        return rect.integral
    }

    /// Image-space polygon of a board-view cell.
    public static func cellPolygon(column: Int, row: Int, homography: Homography) -> [Point2] {
        let c = Double(column), r = Double(row)
        return [Point2(c, r), Point2(c + 1, r), Point2(c + 1, r + 1), Point2(c, r + 1)].map(homography.apply)
    }
}
