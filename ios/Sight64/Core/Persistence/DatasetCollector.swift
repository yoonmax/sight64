import CoreGraphics
import Foundation

/// Opt-in collection of the user's own board images for evaluation and
/// fine-tuning. Nothing is saved unless the user enables collection in
/// Settings ▸ Privacy *and* taps "Save example" for a specific frame.
///
/// Layout (consumed by vision-research/datasets/import_sight64.py):
///   <root>/<uuid>.jpg
///   <root>/<uuid>.json  {placement, corners, orientation, camera, …}
public actor DatasetCollector {
    public struct Example: Codable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var placement: String
        public var corners: [[Double]]?
        public var orientationRotation: Int?
        public var source: String
        public var imageWidth: Int
        public var imageHeight: Int
        public var corrections: [String]
        public var modelPrediction: String?
    }

    public let root: URL

    public init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("sight64-dataset", isDirectory: true)
    }

    @discardableResult
    public func save(image: CGImage, placement: BoardPlacement, corners: BoardCorners?, orientation: BoardOrientation?,
                     source: CameraSourceKind, corrections: [Square], modelPrediction: BoardPlacement?) throws -> UUID {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        guard let jpeg = ImageLoading.jpegData(image, quality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
        try jpeg.write(to: root.appendingPathComponent("\(id.uuidString).jpg"))
        let example = Example(
            id: id, createdAt: Date(), placement: placement.fen,
            corners: corners?.points.map { [$0.x, $0.y] }, orientationRotation: orientation?.rotation,
            source: source.rawValue, imageWidth: image.width, imageHeight: image.height,
            corrections: corrections.map(\.name), modelPrediction: modelPrediction?.fen)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(example).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        return id
    }

    public func count() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasSuffix(".json") }.count
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
}
