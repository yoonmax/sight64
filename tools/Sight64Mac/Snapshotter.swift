import AppKit
import SwiftUI
import Sight64Core
import Sight64UI

/// `sight64-mac --snapshot <photo> <outdir> [--side w|b] [--castling KQkq]`
///
/// Renders the real SwiftUI screens offscreen after driving a real photo
/// through the real pipeline, recogniser and Stockfish. Used for the README
/// screenshots; nothing is mocked. Output PNGs are labelled as macOS renders.
@MainActor
enum Snapshotter {
    /// `sight64-mac --icon <out.png>`: renders the app icon (opaque, 1024 px).
    static func renderIcon(arguments: [String]) {
        guard let i = arguments.firstIndex(of: "--icon"), i + 1 < arguments.count else { return }
        let view = ZStack {
            Color(red: 0.043, green: 0.047, blue: 0.055)
            LogoMark(size: 600).environment(\.colorScheme, .dark)
        }
        .frame(width: 1024, height: 1024)
        let r = ImageRenderer(content: view)
        r.scale = 1
        r.isOpaque = true
        if let cg = r.cgImage { try? ImageLoading.writePNG(cg, to: URL(fileURLWithPath: arguments[i + 1])) }
    }

    static func run(arguments: [String]) async {
        guard let i = arguments.firstIndex(of: "--snapshot"), i + 2 < arguments.count else { return }
        let photo = URL(fileURLWithPath: arguments[i + 1])
        let out = URL(fileURLWithPath: arguments[i + 2], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func arg(_ n: String) -> String? { arguments.firstIndex(of: n).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }

        let session = SessionController(store: SessionStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("sight64-snapshot-\(UUID().uuidString)")))
        session.settings.speech.isMuted = true
        session.settings.advancedMode = true
        await session.start()
        render(HomeView(session: session, glasses: nil, openSession: {}), "01-home", out)

        guard let image = ImageLoading.loadOriented(url: photo) else { print("cannot read photo"); return }
        await session.importPhoto(image)
        for _ in 0..<50 where session.snapshot?.corners == nil { try? await Task.sleep(for: .milliseconds(100)) }
        await session.recognizeNow()
        guard let proposal = session.proposal else { print("no proposal"); return }
        print("recognised: \(proposal.placement.fen)")
        render(BoardEditorView(mode: .calibration, proposal: proposal, onConfirm: { _, _ in }, onCancel: {}), "02-confirm", out, height: 1500)

        var castling: CastlingRights = []
        for ch in arg("--castling") ?? "" {
            switch ch {
            case "K": castling.insert(.whiteKingside)
            case "Q": castling.insert(.whiteQueenside)
            case "k": castling.insert(.blackKingside)
            case "q": castling.insert(.blackQueenside)
            default: break
            }
        }
        let side: PieceColor = arg("--side") == "b" ? .black : .white
        let position = ChessPosition(placement: proposal.placement, sideToMove: side,
                                     castling: castling.intersection(FENManager.plausibleCastlingRights(for: proposal.placement)))
        do {
            try await session.confirmPosition(position, orientation: proposal.orientation?.orientation ?? .whiteAtBottom)
        } catch {
            print("confirm failed: \(error.localizedDescription)")
            return
        }
        // Let the tracker see a few steady frames, then analyse.
        if let src = session.currentSource as? PhotoFrameSource {
            for _ in 0..<4 { src.emitAgain(); try? await Task.sleep(for: .milliseconds(250)) }
        }
        session.perform(.analyzeCurrentPosition)
        for _ in 0..<100 where session.visibleRecommendation == nil { try? await Task.sleep(for: .milliseconds(100)) }
        if let rec = session.visibleRecommendation {
            print("recommendation: \(rec.san) (\(rec.spoken)) score \(rec.score?.displayString ?? "-") depth \(rec.depth)")
        } else {
            print("no recommendation: \(session.recommendationBlocker ?? session.coordinator.status.message)")
        }
        render(SessionView(session: session), "03-analysis", out, height: 1700)
        render(HistoryView(session: session), "04-history", out, height: 1300)
    }

    static func render<V: View>(_ view: V, _ name: String, _ dir: URL, width: CGFloat = 430, height: CGFloat = 932) {
        for scheme in [ColorScheme.dark, .light] {
            let content = view
                .frame(width: width, height: height)
                .background(scheme == .dark ? Color(red: 0.043, green: 0.047, blue: 0.055) : Color(white: 0.97))
                .environment(\.colorScheme, scheme)
                .environment(\.isStaticRender, true)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let cg = renderer.cgImage else { continue }
            let url = dir.appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light").png")
            try? ImageLoading.writePNG(cg, to: url)
            print("wrote \(url.lastPathComponent)")
        }
    }
}
