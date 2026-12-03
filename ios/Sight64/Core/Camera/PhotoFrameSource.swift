import CoreGraphics
import CoreImage
import Foundation
import ImageIO

extension CIImageLike {
    func render(orientation: CGImagePropertyOrientation, maxDimension: Int?) -> CGImage? {
        var ci: CIImage
        switch self {
        case .pixelBuffer(let pb): ci = CIImage(cvPixelBuffer: pb)
        case .cg(let cg): ci = CIImage(cgImage: cg)
        }
        ci = ci.oriented(orientation)
        if let m = maxDimension {
            let longest = max(ci.extent.width, ci.extent.height)
            if longest > CGFloat(m) {
                let s = CGFloat(m) / longest
                ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
            }
        }
        return RGBAImage.sharedContext.createCGImage(ci, from: ci.extent.integral)
    }
}

/// Feeds a single still image through the real pipeline. `emitAgain()`
/// re-sends it, e.g. after the user corrects the board corners.
public final class PhotoFrameSource: CameraFrameSource, @unchecked Sendable {
    public let kind = CameraSourceKind.photo
    public let image: CGImage
    private let broadcaster = FrameStreamBroadcaster()

    public var frames: AsyncStream<CameraFrame> { broadcaster.frames }
    public var states: AsyncStream<SourceConnectionState> { broadcaster.states }
    public var capabilities: SourceCapabilities {
        SourceCapabilities(isLive: false, resolution: CGSize(width: image.width, height: image.height))
    }

    public init(image: CGImage) { self.image = image }

    public convenience init?(url: URL) {
        guard let img = ImageLoading.loadOriented(url: url) else { return nil }
        self.init(image: img)
    }

    public convenience init?(data: Data) {
        guard let img = ImageLoading.loadOriented(data: data) else { return nil }
        self.init(image: img)
    }

    public func start() async throws {
        broadcaster.set(.streaming)
        emitAgain()
    }

    public func emitAgain() {
        broadcaster.send(CameraFrame(image: image, captureTime: ProcessInfo.processInfo.systemUptime, source: .photo,
                                     sequenceNumber: broadcaster.nextSequenceNumber()))
    }

    public func stop() async {
        broadcaster.set(.idle)
        broadcaster.finish()
    }
}
