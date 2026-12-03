import Foundation

/// A recommendation as it was shown during the session.
public struct RecommendationRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID = UUID()
    public var ply: Int
    public var fen: String
    public var san: String
    public var uci: String
    public var score: EngineScore?
    public var depth: Int
    public var createdAt: Date
}

public struct SavedSession: Sendable, Codable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var source: CameraSourceKind
    public var game: ChessGame
    public var recommendations: [RecommendationRecord]
    public var notes: String

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), source: CameraSourceKind,
                game: ChessGame, recommendations: [RecommendationRecord] = [], notes: String = "") {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.source = source
        self.game = game
        self.recommendations = recommendations
        self.notes = notes
    }

    public var pgn: String { PGNManager.export(game) }
    public var moveCount: Int { game.moves.count }
}

/// Stores sessions as individual JSON files in Application Support. Raw
/// camera footage is never stored here.
public actor SessionStore {
    public let directory: URL

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("sight64/sessions", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func save(_ session: SavedSession) throws {
        var s = session
        s.updatedAt = Date()
        let data = try encoder.encode(s)
        try data.write(to: directory.appendingPathComponent("\(s.id.uuidString).json"), options: .atomic)
    }

    public func loadAll() -> [SavedSession] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(SavedSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func delete(_ id: UUID) throws {
        let url = directory.appendingPathComponent("\(id.uuidString).json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Writes PGN or FEN text to a temporary file named for sharing.
    public nonisolated static func exportFile(named name: String, contents: String) throws -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
