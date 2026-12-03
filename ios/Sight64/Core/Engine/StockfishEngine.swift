import CStockfish
import CryptoKit
import Foundation

public struct EngineConfiguration: Sendable, Hashable, Codable {
    public var threads: Int
    public var hashMegabytes: Int
    public var showWDL: Bool

    public init(threads: Int = EngineConfiguration.recommendedThreads, hashMegabytes: Int = 64, showWDL: Bool = true) {
        self.threads = max(1, threads)
        self.hashMegabytes = max(1, hashMegabytes)
        self.showWDL = showWDL
    }

    /// Leaves headroom for the camera and vision pipeline on phones.
    public static var recommendedThreads: Int {
        max(1, min(ProcessInfo.processInfo.activeProcessorCount - 2, 4))
    }
}

public enum EngineError: Error, LocalizedError, Equatable, Sendable {
    case networkMissing(String)
    case networkCorrupt(expectedPrefix: String, actualPrefix: String)
    case startFailed(Int32)
    case notRunning
    case timeout(String)
    case invalidPosition(String)

    public var errorDescription: String? {
        switch self {
        case .networkMissing(let path): "Stockfish network file is missing: \(path)"
        case .networkCorrupt(let e, let a): "Stockfish network failed verification (expected \(e), got \(a))."
        case .startFailed(let code): "Stockfish could not start (code \(code))."
        case .notRunning: "Stockfish is not running."
        case .timeout(let what): "Stockfish did not answer in time (\(what))."
        case .invalidPosition(let why): "Position can't be analysed: \(why)"
        }
    }
}

/// Fans out engine output lines to listeners. Lines arrive on Stockfish's
/// threads, already serialised by Stockfish's own output lock.
final class UCIRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: @Sendable (String) -> Void] = [:]
    private var transcript: [String] = []

    @discardableResult
    func add(_ listener: @escaping @Sendable (String) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { listeners[id] = listener }
        return id
    }

    func remove(_ id: UUID) { _ = lock.withLock { listeners.removeValue(forKey: id) } }

    func deliver(_ line: String) {
        let current = lock.withLock { () -> [@Sendable (String) -> Void] in
            transcript.append(line)
            if transcript.count > 400 { transcript.removeFirst(transcript.count - 400) }
            return Array(listeners.values)
        }
        for listener in current { listener(line) }
    }

    func recentTranscript() -> [String] { lock.withLock { transcript } }
}

private func stockfishLineCallback(context: UnsafeMutableRawPointer?, line: UnsafePointer<CChar>) {
    guard let context else { return }
    Unmanaged<UCIRouter>.fromOpaque(context).takeUnretainedValue().deliver(String(cString: line))
}

/// The in-process Stockfish 19 engine. One instance per process (the
/// underlying UCI loop is global), reached through `StockfishEngine.shared`.
public actor StockfishEngine {
    public static let shared = StockfishEngine()

    public static var networkFileName: String { String(cString: s64_default_network_name()) }

    private let router = UCIRouter()
    private var activeSearch: SearchSession?
    private var configuration = EngineConfiguration()
    public private(set) var engineName: String?
    public private(set) var isRunning = false
    private var verifiedNetworkPath: String?

    private init() {}

    // MARK: Lifecycle

    /// Verifies the NNUE network and starts the engine. Safe to call repeatedly.
    public func start(networkDirectory: URL, configuration: EngineConfiguration = EngineConfiguration()) async throws {
        if isRunning {
            try await configure(configuration)
            return
        }
        let networkURL = networkDirectory.appendingPathComponent(Self.networkFileName)
        try await Self.verifyNetwork(at: networkURL, cachedPath: verifiedNetworkPath)
        verifiedNetworkPath = networkURL.path

        let context = Unmanaged.passUnretained(router).toOpaque()
        let status = networkDirectory.path.withCString { s64_engine_start($0, stockfishLineCallback, context) }
        guard status == 0 || status == 1 else { throw EngineError.startFailed(status) }
        isRunning = true

        let idLine = try await exchange("uci", until: { $0 == "uciok" }, timeout: 10, collectAll: true)
        if let nameLine = idLine.first(where: { $0.hasPrefix("id name ") }) {
            engineName = String(nameLine.dropFirst("id name ".count))
        }
        try await configure(configuration)
    }

    public func configure(_ configuration: EngineConfiguration) async throws {
        guard isRunning else { throw EngineError.notRunning }
        await stopSearch()
        self.configuration = configuration
        send("setoption name Threads value \(configuration.threads)")
        send("setoption name Hash value \(configuration.hashMegabytes)")
        send("setoption name UCI_ShowWDL value \(configuration.showWDL)")
        _ = try await exchange("isready", until: { $0 == "readyok" }, timeout: 15)
    }

    /// Clears the hash and search history (call when a new game starts).
    public func newGame() async throws {
        guard isRunning else { throw EngineError.notRunning }
        await stopSearch()
        send("ucinewgame")
        _ = try await exchange("isready", until: { $0 == "readyok" }, timeout: 15)
    }

    public func shutdown() async {
        await stopSearch()
        s64_engine_shutdown()
        isRunning = false
    }

    public var currentConfiguration: EngineConfiguration { configuration }

    public func diagnosticsTranscript() -> [String] { router.recentTranscript() }

    // MARK: Search

    /// Starts a search. Any search already running is stopped first, so a new
    /// confirmed position always pre-empts analysis of an older one.
    /// The stream yields progressive snapshots and finishes after `bestmove`.
    public nonisolated func analyze(_ request: SearchRequest) -> AsyncThrowingStream<EngineAnalysis, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { await self.runSearch(request, continuation: continuation) }
            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    task.cancel()
                    Task { await self.cancelSearch(stateID: request.stateID) }
                }
            }
        }
    }

    /// Convenience: runs a search to completion and returns the final snapshot.
    public func bestAnalysis(_ request: SearchRequest) async throws -> EngineAnalysis {
        var last: EngineAnalysis?
        for try await snapshot in analyze(request) { last = snapshot }
        guard let last else { throw EngineError.notRunning }
        return last
    }

    /// Stops the running search (if any) and waits for its `bestmove`.
    public func stopSearch() async {
        guard let search = activeSearch else { return }
        search.requestCancel()
        send("stop")
        await search.waitUntilFinished()
        if activeSearch === search { activeSearch = nil }
    }

    private func cancelSearch(stateID: UInt64) async {
        guard let search = activeSearch, search.request.stateID == stateID, !search.isFinished else { return }
        await stopSearch()
    }

    private func runSearch(_ request: SearchRequest, continuation: AsyncThrowingStream<EngineAnalysis, Error>.Continuation) async {
        guard isRunning else {
            continuation.finish(throwing: EngineError.notRunning)
            return
        }
        let issues = FENManager.issues(in: request.position)
        guard issues.isEmpty else {
            continuation.finish(throwing: EngineError.invalidPosition(issues.map(\.description).joined(separator: " ")))
            return
        }
        await stopSearch()
        if Task.isCancelled {
            continuation.finish()
            return
        }
        let search = SearchSession(request: request, continuation: continuation)
        activeSearch = search
        let listener = router.add { line in search.handle(line) }
        send("setoption name MultiPV value \(request.multiPV)")
        send(request.positionCommand)
        send(request.goCommand)
        await search.waitUntilFinished()
        router.remove(listener)
        if activeSearch === search { activeSearch = nil }
    }

    // MARK: Plumbing

    private func send(_ command: String) {
        command.withCString { s64_engine_send($0) }
    }

    /// Sends a command and waits for a line matching `until`.
    private func exchange(_ command: String, until: @escaping @Sendable (String) -> Bool,
                          timeout: TimeInterval, collectAll: Bool = false) async throws -> [String] {
        let box = LineWaiter(predicate: until, collectAll: collectAll)
        let id = router.add { line in box.offer(line) }
        defer { router.remove(id) }
        send(command)
        return try await box.wait(timeout: timeout, label: command)
    }

    /// Checks that the NNUE file exists and its SHA-256 matches the
    /// 12-hex-digit prefix in its name. Stockfish terminates the process if it
    /// cannot load its network, so this must pass before the engine starts.
    static func verifyNetwork(at url: URL, cachedPath: String?) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw EngineError.networkMissing(url.path)
        }
        if cachedPath == url.path { return }
        let expected = String(url.lastPathComponent.dropFirst(3).prefix(12))
        let actual = try await Task.detached(priority: .userInitiated) { () throws -> String in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(12).description
        }.value
        guard actual == expected else { throw EngineError.networkCorrupt(expectedPrefix: expected, actualPrefix: actual) }
    }
}

/// Waits for a specific engine line, with a timeout.
private final class LineWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private let predicate: @Sendable (String) -> Bool
    private let collectAll: Bool
    private var lines: [String] = []
    private var continuation: CheckedContinuation<[String], Error>?
    private var result: Result<[String], Error>?

    init(predicate: @escaping @Sendable (String) -> Bool, collectAll: Bool) {
        self.predicate = predicate
        self.collectAll = collectAll
    }

    func offer(_ line: String) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        if collectAll { lines.append(line) }
        guard predicate(line) else { lock.unlock(); return }
        if !collectAll { lines = [line] }
        finishLocked(.success(lines))
    }

    func wait(timeout: TimeInterval, label: String) async throws -> [String] {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.expire(label: label)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func expire(label: String) {
        lock.lock()
        if result == nil { finishLocked(.failure(EngineError.timeout(label))) } else { lock.unlock() }
    }

    /// Must be called with `lock` held; releases it.
    private func finishLocked(_ result: Result<[String], Error>) {
        self.result = result
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }
}

/// Accumulates `info` lines for one search and emits snapshots.
final class SearchSession: @unchecked Sendable {
    let request: SearchRequest
    private let continuation: AsyncThrowingStream<EngineAnalysis, Error>.Continuation
    private let lock = NSLock()
    private var lines: [Int: EngineLine] = [:]
    private var nodes = 0, nps = 0, elapsed = 0, tbhits = 0
    private var cancelRequested = false
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var lastYield = Date.distantPast
    private var lastYieldDepth = 0

    init(request: SearchRequest, continuation: AsyncThrowingStream<EngineAnalysis, Error>.Continuation) {
        self.request = request
        self.continuation = continuation
    }

    var isFinished: Bool { lock.withLock { finished } }

    func requestCancel() { lock.withLock { cancelRequested = true } }

    func handle(_ line: String) {
        switch UCIParser.parse(line) {
        case .info(let info):
            lock.lock()
            guard !finished else { lock.unlock(); return }
            if let n = info.nodes { nodes = n }
            if let n = info.nodesPerSecond { nps = n }
            if let t = info.timeMilliseconds { elapsed = t }
            if let t = info.tablebaseHits { tbhits = t }
            guard info.hasScore, let depth = info.depth, !info.pv.isEmpty,
                  let score = info.score(sideToMove: request.position.sideToMove) else {
                lock.unlock(); return
            }
            let (moves, san) = Self.decodePV(info.pv, from: request.position)
            guard !moves.isEmpty else { lock.unlock(); return }
            lines[info.multipv] = EngineLine(
                multipv: info.multipv, depth: depth, selectiveDepth: info.selectiveDepth, score: score,
                isBound: info.lowerBound || info.upperBound,
                wdl: info.whitePerspectiveWDL(sideToMove: request.position.sideToMove),
                pv: moves, pvSAN: san)
            let now = Date()
            let shouldYield = now.timeIntervalSince(lastYield) > 0.12 || depth > lastYieldDepth
            var snapshot: EngineAnalysis?
            if shouldYield && info.multipv == 1 || shouldYield && lines.count >= request.multiPV {
                lastYield = now
                lastYieldDepth = depth
                snapshot = makeSnapshotLocked(status: .searching, bestMove: nil)
            }
            lock.unlock()
            if let snapshot { continuation.yield(snapshot) }

        case .bestMove(let uci, _):
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let best = Move(uci: uci).flatMap { request.position.isLegal($0) ? $0 : nil }
            let snapshot = makeSnapshotLocked(status: cancelRequested ? .cancelled : .completed, bestMove: best)
            let pending = waiters
            waiters = []
            lock.unlock()
            continuation.yield(snapshot)
            continuation.finish()
            pending.forEach { $0.resume() }

        default:
            break
        }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished {
                lock.unlock()
                c.resume()
            } else {
                waiters.append(c)
                lock.unlock()
            }
        }
    }

    private func makeSnapshotLocked(status: SearchStatus, bestMove: Move?) -> EngineAnalysis {
        let ordered = lines.values.sorted { $0.multipv < $1.multipv }.filter { $0.multipv <= request.multiPV }
        return EngineAnalysis(
            stateID: request.stateID, fen: request.position.fen, profile: request.profile, lines: ordered,
            bestMove: bestMove ?? ordered.first?.pv.first, nodes: nodes, nodesPerSecond: nps,
            elapsedMilliseconds: elapsed, status: status, tablebaseHits: tbhits)
    }

    /// Converts a UCI principal variation into legal moves plus SAN, stopping at
    /// the first move that isn't legal (which would indicate a desync).
    static func decodePV(_ pv: [String], from position: ChessPosition, sanLimit: Int = 16) -> ([Move], [String]) {
        var moves: [Move] = []
        var san: [String] = []
        var current = position
        for token in pv {
            guard let move = Move(uci: token), current.isLegal(move) else { break }
            if moves.count < sanLimit { san.append(current.san(for: move)) }
            moves.append(move)
            current = current.applyingUnchecked(move)
            if moves.count >= sanLimit { break }
        }
        return (moves, san)
    }
}
