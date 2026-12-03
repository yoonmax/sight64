import CoreGraphics
import CoreML
import Foundation

public enum RecognitionModel: String, Sendable, Codable, CaseIterable, Identifiable {
    /// ChessQ V6 Nano — 12 M parameters, 384×384 tight board crop.
    case chessqNano = "cq-nano-384-v6-coreml-fp16-r1"
    /// ChessQ V6 Lite — 32 M parameters (ViT-S/14), 644×644 full image, predicts viewing direction.
    case chessqLite = "cq-vit-s-644-v6-seed1-coreml-fp16-r1"

    public var id: String { rawValue }
    public var inputSize: Int { self == .chessqNano ? 384 : 644 }
    public var displayName: String { self == .chessqNano ? "ChessQ Nano V6" : "ChessQ Lite V6" }
    public var needsBoardCrop: Bool { self == .chessqNano }
    public var predictsViewingDirection: Bool { self == .chessqLite }
}

public enum RecognitionError: Error, LocalizedError, Sendable {
    case modelNotInstalled(RecognitionModel)
    case badOutput(String)
    case noBoard

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let m): "\(m.displayName) is not installed. See docs/MODEL_SETUP.md."
        case .badOutput(let s): "Unexpected model output: \(s)"
        case .noBoard: "A board crop is required for this model."
        }
    }
}

/// Locates model files. Search order mirrors `EngineResources`: env override,
/// app bundle (compiled .mlmodelc or .mlpackage), then the repository's `models/`.
public enum ModelResources {
    public static func modelURL(_ model: RecognitionModel, bundle: Bundle = .main) -> URL? {
        var dirs: [URL] = []
        if let env = ProcessInfo.processInfo.environment["SIGHT64_MODELS_DIR"] { dirs.append(URL(fileURLWithPath: env)) }
        if let r = bundle.resourceURL { dirs += [r, r.appendingPathComponent("models")] }
        if let support = applicationSupportModels { dirs.append(support) }
        dirs.append(EngineResources.repositoryRoot.appendingPathComponent("models"))
        for dir in dirs {
            for ext in ["mlmodelc", "mlpackage"] {
                let url = dir.appendingPathComponent("\(model.rawValue).\(ext)")
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    public static var applicationSupportModels: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("sight64/models", isDirectory: true)
    }

    public static func isInstalled(_ model: RecognitionModel) -> Bool { modelURL(model) != nil }
}

/// Runs a ChessQueries Core ML model. Preprocessing follows the published
/// manifest exactly: RGB, antialiased bilinear resize to N×N in float32 with
/// no aspect preservation, ImageNet mean/std normalisation, NCHW layout.
public final class ChessQRecognizer: @unchecked Sendable {
    public let model: RecognitionModel
    private let mlModel: MLModel
    private let lock = NSLock()

    public init(model: RecognitionModel, computeUnits: MLComputeUnits = .cpuAndGPU) throws {
        self.model = model
        guard let url = ModelResources.modelURL(model) else { throw RecognitionError.modelNotInstalled(model) }
        let compiled = try Self.compiledURL(for: url)
        let config = MLModelConfiguration()
        // The model author validated FP16 numerics on .cpuAndGPU.
        config.computeUnits = computeUnits
        mlModel = try MLModel(contentsOf: compiled, configuration: config)
    }

    /// Compiles an .mlpackage once and caches the .mlmodelc next to it (or in caches).
    static func compiledURL(for url: URL) throws -> URL {
        if url.pathExtension == "mlmodelc" { return url }
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("sight64-compiled-models", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("Manifest.json").path)
        let stamp = Int((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let target = cacheDir.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(stamp).mlmodelc")
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let temp = try MLModel.compileModel(at: url)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    /// Recognises a board. For Nano pass the piece-inclusive crop; for Lite
    /// pass the full frame (or a generous crop).
    public func recognize(_ image: RGBAImage) throws -> BoardObservation {
        let start = DispatchTime.now().uptimeNanoseconds
        let size = model.inputSize
        let tensor = Self.preprocess(image, size: size)
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: size), NSNumber(value: size)], dataType: .float32)
        // Respect the array's strides: Core ML may pad rows.
        tensor.withUnsafeBufferPointer { src in
            array.withUnsafeMutableBytes { dst, strides in
                let p = dst.baseAddress!.assumingMemoryBound(to: Float.self)
                for c in 0..<3 {
                    for y in 0..<size {
                        let srcRow = (c * size + y) * size
                        let dstRow = c * strides[1] + y * strides[2]
                        if strides[3] == 1 {
                            (p + dstRow).update(from: src.baseAddress! + srcRow, count: size)
                        } else {
                            for x in 0..<size { p[dstRow + x * strides[3]] = src[srcRow + x] }
                        }
                    }
                }
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: array)])
        let output = try lock.withLock { try mlModel.prediction(from: provider) }
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue, logits.count == 64 * 13 else {
            throw RecognitionError.badOutput("logits")
        }
        let values = Self.floats(logits)
        var direction: (cos: Float, sin: Float)?
        if let d = output.featureValue(for: "viewing_direction")?.multiArrayValue, d.count == 2 {
            let v = Self.floats(d)
            direction = (v[0], v[1])
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        return .fromCanonicalLogits(values, source: model.displayName, latencyMilliseconds: ms, viewingDirection: direction)
    }

    /// Reads an MLMultiArray in logical (row-major) order, honouring strides
    /// and element type.
    static func floats(_ a: MLMultiArray) -> [Float] {
        let shape = a.shape.map(\.intValue)
        let strides = a.strides.map(\.intValue)
        var out = [Float](repeating: 0, count: a.count)
        var index = [Int](repeating: 0, count: shape.count)
        for i in 0..<a.count {
            var rem = i
            for d in stride(from: shape.count - 1, through: 0, by: -1) {
                index[d] = rem % shape[d]
                rem /= shape[d]
            }
            let offset = zip(index, strides).reduce(0) { $0 + $1.0 * $1.1 }
            out[i] = element(a, offset)
        }
        return out
    }

    private static func element(_ a: MLMultiArray, _ offset: Int) -> Float {
        switch a.dataType {
        case .float32: return a.dataPointer.assumingMemoryBound(to: Float.self)[offset]
        case .float16: return Float(a.dataPointer.assumingMemoryBound(to: Float16.self)[offset])
        case .double: return Float(a.dataPointer.assumingMemoryBound(to: Double.self)[offset])
        default: return a[offset].floatValue
        }
    }

    // MARK: Preprocessing

    static let mean: [Float] = [0.485, 0.456, 0.406]
    static let std: [Float] = [0.229, 0.224, 0.225]

    /// NCHW float32 tensor, normalised.
    public static func preprocess(_ image: RGBAImage, size: Int) -> [Float] {
        let resized = AntialiasedResize.resizeRGB(image, width: size, height: size)
        var out = [Float](repeating: 0, count: 3 * size * size)
        let plane = size * size
        for i in 0..<plane {
            for c in 0..<3 {
                out[c * plane + i] = (resized[i * 3 + c] / 255 - mean[c]) / std[c]
            }
        }
        return out
    }
}

/// Separable antialiased bilinear (triangle filter) resampling, matching
/// PIL / torchvision `antialias=True` bilinear resizing in float32.
public enum AntialiasedResize {
    struct Taps {
        var start: [Int]
        var count: [Int]
        var weights: [Float]  // flattened, `maxTaps` per output
        var maxTaps: Int
    }

    static func taps(inSize: Int, outSize: Int) -> Taps {
        let scale = Double(inSize) / Double(outSize)
        let filterScale = max(scale, 1)
        let support = 1.0 * filterScale
        let maxTaps = Int(ceil(support)) * 2 + 1
        var start = [Int](repeating: 0, count: outSize)
        var count = [Int](repeating: 0, count: outSize)
        var weights = [Float](repeating: 0, count: outSize * maxTaps)
        for i in 0..<outSize {
            let center = (Double(i) + 0.5) * scale
            let xmin = max(Int(center - support + 0.5), 0)
            let xmax = min(Int(center + support + 0.5), inSize)
            var ws: [Double] = []
            for x in xmin..<xmax {
                let t = (Double(x) - center + 0.5) / filterScale
                ws.append(max(0, 1 - abs(t)))
            }
            let total = ws.reduce(0, +)
            start[i] = xmin
            count[i] = min(ws.count, maxTaps)
            for k in 0..<count[i] { weights[i * maxTaps + k] = Float(total > 0 ? ws[k] / total : 0) }
        }
        return Taps(start: start, count: count, weights: weights, maxTaps: maxTaps)
    }

    /// Returns interleaved RGB float32 (0...255) of `width`×`height`.
    public static func resizeRGB(_ image: RGBAImage, width: Int, height: Int) -> [Float] {
        let hx = taps(inSize: image.width, outSize: width)
        let vy = taps(inSize: image.height, outSize: height)
        // Horizontal pass: image.height × width × 3
        var horizontal = [Float](repeating: 0, count: image.height * width * 3)
        image.pixels.withUnsafeBufferPointer { src in
            horizontal.withUnsafeMutableBufferPointer { dst in
                for y in 0..<image.height {
                    let rowBase = y * image.width * 4
                    for x in 0..<width {
                        var r: Float = 0, g: Float = 0, b: Float = 0
                        let s = hx.start[x], wBase = x * hx.maxTaps
                        for k in 0..<hx.count[x] {
                            let w = hx.weights[wBase + k]
                            let p = rowBase + (s + k) * 4
                            r += w * Float(src[p]); g += w * Float(src[p + 1]); b += w * Float(src[p + 2])
                        }
                        let o = (y * width + x) * 3
                        dst[o] = r; dst[o + 1] = g; dst[o + 2] = b
                    }
                }
            }
        }
        var out = [Float](repeating: 0, count: width * height * 3)
        horizontal.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let s = vy.start[y], wBase = y * vy.maxTaps
                    for x in 0..<width {
                        var r: Float = 0, g: Float = 0, b: Float = 0
                        for k in 0..<vy.count[y] {
                            let w = vy.weights[wBase + k]
                            let p = ((s + k) * width + x) * 3
                            r += w * src[p]; g += w * src[p + 1]; b += w * src[p + 2]
                        }
                        let o = (y * width + x) * 3
                        dst[o] = r; dst[o + 1] = g; dst[o + 2] = b
                    }
                }
            }
        }
        return out
    }
}
