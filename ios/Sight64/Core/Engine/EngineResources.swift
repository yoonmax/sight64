import Foundation

/// Locates the Stockfish NNUE network on disk.
///
/// Search order:
/// 1. `SIGHT64_NNUE_DIR` environment variable (developer override)
/// 2. The app bundle's resources (the iOS app copies `engine/nnue/*.nnue` in)
/// 3. The repository's `engine/nnue` directory (macOS tools and `swift test`)
public enum EngineResources {
    public static func networkDirectory(bundle: Bundle = .main) -> URL? {
        let name = StockfishEngine.networkFileName
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["SIGHT64_NNUE_DIR"] {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        if let resources = bundle.resourceURL {
            candidates.append(resources)
            candidates.append(resources.appendingPathComponent("nnue", isDirectory: true))
        }
        candidates.append(repositoryRoot.appendingPathComponent("engine/nnue", isDirectory: true))
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) }
    }

    /// The repository root, derived from this source file's location.
    public static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Engine
            .deletingLastPathComponent() // Core
            .deletingLastPathComponent() // Sight64
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo
    }
}
