import SwiftUI
import Sight64Core

/// Move list, replay, review, export and saved sessions.
public struct HistoryView: View {
    @Bindable var session: SessionController
    @State private var replayPly: Double = 0
    @State private var exportURL: URL?

    public init(session: SessionController) { self.session = session }

    private var game: ChessGame { session.game }

    public var body: some View {
        AdaptiveScroll {
            VStack(alignment: .leading, spacing: 16) {
                Text("History").font(.system(size: 30, weight: .bold, design: .rounded))
                replay
                moveList
                reviewSection
                exportSection
                savedSessions
            }
            .padding()
        }
        .onChange(of: game.moves.count) { replayPly = Double(game.moves.count) }
        .onAppear { replayPly = Double(game.moves.count) }
    }

    private var replay: some View {
        let ply = min(Int(replayPly.rounded()), game.moves.count)
        let position = game.positions[ply]
        return VStack(spacing: 10) {
            BoardView(placement: position.placement, whiteAtBottom: session.settings.playerColor != .black,
                      highlights: BoardHighlights(lastMove: ply > 0 ? game.moves[ply - 1].move : nil))
                .frame(maxWidth: 420)
            if !game.moves.isEmpty {
                HStack {
                    IconButton("backward.end", label: "Start") { replayPly = 0 }
                    IconButton("chevron.left", label: "Previous move") { replayPly = max(0, replayPly - 1) }
                    Slider(value: $replayPly, in: 0...Double(game.moves.count), step: 1).accessibilityLabel("Replay position")
                    IconButton("chevron.right", label: "Next move") { replayPly = min(Double(game.moves.count), replayPly + 1) }
                }
                Text(ply == 0 ? "Start position" : "After \(game.moves[ply - 1].san)").font(.callout).foregroundStyle(.secondary)
            }
        }
        .glassPanel(padding: 12)
    }

    private var moveList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Moves").font(.headline)
                Spacer()
                Text(game.outcome.summary).font(.caption).foregroundStyle(.secondary)
            }
            if game.moves.isEmpty {
                Text("No moves yet. Moves confirmed by the camera or played on the board appear here.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            let reviewByPly = Dictionary(uniqueKeysWithValues: (session.review?.moves ?? []).map { ($0.ply, $0) })
            LazyVGrid(columns: [GridItem(.fixed(36)), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                ForEach(Array(stride(from: 0, to: game.moves.count, by: 2)), id: \.self) { i in
                    Text("\(game.positions[i].fullmoveNumber).").font(Theme.monoDigits(13, weight: .regular)).foregroundStyle(.secondary)
                    moveCell(i, reviewByPly[i + 1])
                    if i + 1 < game.moves.count { moveCell(i + 1, reviewByPly[i + 2]) } else { Text("") }
                }
            }
        }
        .glassPanel(padding: 12)
    }

    private func moveCell(_ index: Int, _ review: GameReview.MoveReview?) -> some View {
        let m = game.moves[index]
        return Button { replayPly = Double(index + 1) } label: {
            HStack(spacing: 4) {
                Text(m.san + (review?.judgement.symbol ?? "")).font(.system(size: 15, weight: .medium, design: .monospaced))
                if m.source == .vision { Image(systemName: "camera").font(.caption2).foregroundStyle(.secondary) }
                if let e = m.evaluation { Text(e.displayString).font(Theme.monoDigits(11, weight: .regular)).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(Int(replayPly) == index + 1 ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(m.san)\(review.map { ", \($0.judgement.rawValue)" } ?? "")")
    }

    @ViewBuilder
    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Game review").font(.headline)
                Spacer()
                if let p = session.reviewProgress {
                    ProgressView(value: p).frame(width: 120)
                } else {
                    Button("Review game") { Task { await session.runReview() } }
                        .disabled(game.moves.isEmpty)
                }
            }
            if let review = session.review {
                let flagged = review.moves.filter { [.blunder, .mistake, .missedMate, .inaccuracy].contains($0.judgement) }
                if flagged.isEmpty {
                    Text("No mistakes found at this search depth.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(flagged) { m in
                    HStack(alignment: .firstTextBaseline) {
                        Text(label(m.judgement)).font(.caption.weight(.bold)).foregroundStyle(color(m.judgement))
                            .frame(width: 84, alignment: .leading)
                        Text("\(m.ply / 2 + 1)\(m.mover == .white ? "." : "...") \(m.san)").font(.system(.callout, design: .monospaced))
                        Spacer()
                        if let best = m.bestMoveSAN { Text("best \(best)").font(.callout).foregroundStyle(.secondary) }
                    }
                }
                Text("Judgements use the change in expected score at \(AnalysisProfile.review.defaultMoveTimeMilliseconds) ms per position.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .glassPanel(padding: 12)
    }

    private func label(_ j: GameReview.Judgement) -> String {
        switch j {
        case .blunder: "Blunder ??"
        case .mistake: "Mistake ?"
        case .inaccuracy: "Inaccuracy ?!"
        case .missedMate: "Missed mate"
        case .best: "Best"
        case .good: "Good"
        }
    }

    private func color(_ j: GameReview.Judgement) -> Color {
        switch j {
        case .blunder, .missedMate: Theme.danger
        case .mistake: Theme.warning
        default: .secondary
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Export").font(.headline)
            HStack {
                if let url = try? session.exportPGN() {
                    ShareLink(item: url) { Label("PGN", systemImage: "square.and.arrow.up") }.buttonStyle(.bordered)
                }
                if let url = try? session.exportFEN() {
                    ShareLink(item: url) { Label("FEN", systemImage: "square.and.arrow.up") }.buttonStyle(.bordered)
                }
                Spacer()
                Button { Task { await session.saveSession() } } label: { Label("Save", systemImage: "tray.and.arrow.down") }
                    .buttonStyle(.bordered)
            }
            Text(game.currentPosition.fen).font(.system(.caption, design: .monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
        }
        .glassPanel(padding: 12)
    }

    @ViewBuilder
    private var savedSessions: some View {
        if !session.savedSessions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Saved sessions").font(.headline)
                ForEach(session.savedSessions) { s in
                    HStack {
                        Button { session.loadSession(s) } label: {
                            VStack(alignment: .leading) {
                                Text(s.title).font(.subheadline.weight(.semibold))
                                Text("\(s.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(s.recommendations.count) recommendations")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button(role: .destructive) { Task { await session.deleteSession(s.id) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete session")
                    }
                    .padding(10)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}
