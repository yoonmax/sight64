import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageLoading {
    /// Decodes an image file with its EXIF orientation applied, optionally
    /// limiting the longest side.
    public static func loadOriented(url: URL, maxPixelSize: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return oriented(source: source, maxPixelSize: maxPixelSize)
    }

    public static func loadOriented(data: Data, maxPixelSize: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return oriented(source: source, maxPixelSize: maxPixelSize)
    }

    private static func oriented(source: CGImageSource, maxPixelSize: Int?) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize ?? max(w, h, 1),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    public static func jpegData(_ image: CGImage, quality: Double = 0.9) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

/// Draws detection overlays for diagnostics and documentation.
public enum OverlayRenderer {
    public static func render(_ base: CGImage, corners: BoardCorners?, groundTruth: [Point2]? = nil,
                              orientation: BoardOrientation? = nil) -> CGImage? {
        let w = base.width, h = base.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip to top-left origin.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let lineWidth = CGFloat(max(w, h)) / 400
        if let gt = groundTruth, gt.count == 4 {
            ctx.setStrokeColor(CGColor(red: 1, green: 0.8, blue: 0, alpha: 0.9))
            ctx.setLineWidth(lineWidth)
            ctx.setLineDash(phase: 0, lengths: [lineWidth * 4, lineWidth * 3])
            ctx.addLines(between: gt.map { CGPoint(x: $0.x, y: $0.y) } + [CGPoint(x: gt[0].x, y: gt[0].y)])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        guard let corners, let hgr = corners.boardToImage else { return ctx.makeImage() }
        ctx.setStrokeColor(CGColor(red: 0.2, green: 0.85, blue: 1, alpha: 0.85))
        ctx.setLineWidth(lineWidth * 0.6)
        for k in 0...8 {
            let a = hgr.apply(Point2(Double(k), 0)), b = hgr.apply(Point2(Double(k), 8))
            let c = hgr.apply(Point2(0, Double(k))), d = hgr.apply(Point2(8, Double(k)))
            ctx.move(to: CGPoint(x: a.x, y: a.y)); ctx.addLine(to: CGPoint(x: b.x, y: b.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y)); ctx.addLine(to: CGPoint(x: d.x, y: d.y))
        }
        ctx.strokePath()
        ctx.setFillColor(CGColor(red: 1, green: 0.3, blue: 0.4, alpha: 1))
        for p in corners.points {
            let r = lineWidth * 3
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        if let orientation {
            // Mark a1 so the orientation is visible.
            let cell = orientation.cell(of: Square("a1")!)
            let center = hgr.apply(Point2(Double(cell.column) + 0.5, Double(cell.row) + 0.5))
            let r = lineWidth * 5
            ctx.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 0.9))
            ctx.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }
        return ctx.makeImage()
    }
}
