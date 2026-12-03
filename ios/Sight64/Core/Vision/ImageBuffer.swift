import Accelerate
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// A tightly packed 8-bit RGBA image in top-left-origin pixel coordinates.
/// This is the single interchange format of the vision pipeline, whatever
/// camera produced the frame.
public struct RGBAImage: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, pixels: Array(repeating: fill, count: width * height * 4))
    }

    /// Draws a CGImage into RGBA8 storage, optionally downscaling so that the
    /// longest side is at most `maxDimension`.
    public init?(cgImage: CGImage, maxDimension: Int? = nil) {
        var w = cgImage.width, h = cgImage.height
        if let m = maxDimension, max(w, h) > m {
            let s = Double(m) / Double(max(w, h))
            w = max(1, Int((Double(w) * s).rounded()))
            h = max(1, Int((Double(h) * s).rounded()))
        }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: buffer)
    }

    /// Converts a BGRA or YUV camera pixel buffer.
    public init?(pixelBuffer: CVPixelBuffer, maxDimension: Int? = nil, context: CIContext = RGBAImage.sharedContext) {
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = context.createCGImage(ci, from: ci.extent) else { return nil }
        self.init(cgImage: cg, maxDimension: maxDimension)
    }

    public nonisolated(unsafe) static let sharedContext = CIContext(options: [.cacheIntermediates: false])

    public func makeCGImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    @inline(__always)
    public func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }

    /// Bilinear sample at a sub-pixel location (clamped to the image).
    @inline(__always)
    public func sample(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        let fx = min(max(x - 0.5, 0), Double(width - 1))
        let fy = min(max(y - 0.5, 0), Double(height - 1))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let ax = fx - Double(x0), ay = fy - Double(y0)
        var out = (0.0, 0.0, 0.0)
        pixels.withUnsafeBufferPointer { p in
            func c(_ xx: Int, _ yy: Int, _ ch: Int) -> Double { Double(p[(yy * width + xx) * 4 + ch]) }
            for ch in 0..<3 {
                let top = c(x0, y0, ch) * (1 - ax) + c(x1, y0, ch) * ax
                let bottom = c(x0, y1, ch) * (1 - ax) + c(x1, y1, ch) * ax
                let v = top * (1 - ay) + bottom * ay
                switch ch {
                case 0: out.0 = v
                case 1: out.1 = v
                default: out.2 = v
                }
            }
        }
        return out
    }

    /// Luma (Rec. 601) as Float in 0...255.
    public func grayscale() -> GrayImage {
        var out = [Float](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { p in
            for i in 0..<(width * height) {
                out[i] = 0.299 * Float(p[i * 4]) + 0.587 * Float(p[i * 4 + 1]) + 0.114 * Float(p[i * 4 + 2])
            }
        }
        return GrayImage(width: width, height: height, values: out)
    }

    /// Crops an axis-aligned rectangle (clamped to the image).
    public func cropped(to rect: CGRect) -> RGBAImage {
        let x0 = max(0, Int(rect.minX.rounded(.down))), y0 = max(0, Int(rect.minY.rounded(.down)))
        let x1 = min(width, Int(rect.maxX.rounded(.up))), y1 = min(height, Int(rect.maxY.rounded(.up)))
        let w = max(1, x1 - x0), h = max(1, y1 - y0)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let src = ((y0 + y) * width + x0) * 4
            out.replaceSubrange(y * w * 4..<(y + 1) * w * 4, with: pixels[src..<(src + w * 4)])
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }
}

/// Single-channel float image.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        precondition(values.count == width * height)
        self.width = width
        self.height = height
        self.values = values
    }

    @inline(__always) public subscript(x: Int, y: Int) -> Float { values[y * width + x] }

    /// Separable Gaussian blur with edge clamping.
    public func blurred(sigma: Float) -> GrayImage {
        let radius = max(1, Int((sigma * 3).rounded(.up)))
        var kernel = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        let w = width, h = height
        var horizontal = [Float](repeating: 0, count: values.count)
        var out = [Float](repeating: 0, count: values.count)
        values.withUnsafeBufferPointer { src in
            horizontal.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var acc: Float = 0
                        for k in -radius...radius {
                            let xx = min(max(x + k, 0), w - 1)
                            acc += kernel[k + radius] * src[row + xx]
                        }
                        dst[row + x] = acc
                    }
                }
            }
        }
        horizontal.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    for x in 0..<w {
                        var acc: Float = 0
                        for k in -radius...radius {
                            let yy = min(max(y + k, 0), h - 1)
                            acc += kernel[k + radius] * src[yy * w + x]
                        }
                        dst[y * w + x] = acc
                    }
                }
            }
        }
        return GrayImage(width: w, height: h, values: out)
    }

    /// Downscale by an integer factor using box averaging.
    public func downsampled(by factor: Int) -> GrayImage {
        guard factor > 1 else { return self }
        let w = width / factor, h = height / factor
        var out = [Float](repeating: 0, count: w * h)
        let norm = 1 / Float(factor * factor)
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for dy in 0..<factor {
                    let base = (y * factor + dy) * width + x * factor
                    for dx in 0..<factor { s += values[base + dx] }
                }
                out[y * w + x] = s * norm
            }
        }
        return GrayImage(width: w, height: h, values: out)
    }
}
