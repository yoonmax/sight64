import SwiftUI
import Sight64Core

/// Recommendation + evaluation + alternatives. The big move text and the
/// Analyze / Repeat controls are always on the same screen as the board.
struct AnalysisPanel: View {
    @Bindable var session: SessionController
    var compact = false

    private var coordinator: AnalysisCoordinator { session.coordinator }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let analysis = coordinator.analysis, analysis.stateID == coordinator.currentState?.id {
                EvaluationBar(score: analysis.score, wdl: analysis.primaryLine?.wdl)
                if !compact { lines(analysis) }
            }
            controls
            if session.settings.advancedMode, !compact, let a = coordinator.analysis { engineDetails(a) }
        }
        .glassPanel()
    }

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                if let rec = session.visibleRecommendation {
                    Text(rec.san)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                        .accessibilityLabel("Recommended move: \(rec.spoken)")
                    Text(rec.spoken).font(.callout).foregroundStyle(.secondary)
                } else if session.isPuzzleWaitingForMove {
                    Text("Your move").font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("Play the move you think is best on the board.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(statusLine)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(blocked ? Theme.warning : .primary)
                }
            }
            Spacer()
            if let score = coordinator.analysis?.score, coordinator.analysis?.stateID == coordinator.currentState?.id {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(score.displayString).font(Theme.monoDigits(22))
                    Text(sideToMoveText).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Evaluation \(score.spokenDescription)")
            }
        }
        if let result = session.puzzleResult {
            Label(result.matched ? "You found the engine's move \(result.engineSAN)" :
                    "You played \(result.playedSAN); Stockfish preferred \(result.engineSAN)",
                  systemImage: result.matched ? "checkmark.circle.fill" : "lightbulb")
                .font(.callout)
                .foregroundStyle(result.matched ? Theme.accent : Theme.warning)
        }
    }

    private var headline: String {
        if session.visibleRecommendation != nil { return "Best move" }
        if case .searching = coordinator.status { return "Stockfish" }
        return "Status"
    }

    private var blocked: Bool {
        if case .unavailable = coordinator.status { return true }
        return session.recommendationBlocker != nil
    }

    private var statusLine: String {
        if let blocker = session.recommendationBlocker { return blocker }
        return coordinator.status.message
    }

    private var sideToMoveText: String {
        coordinator.currentState.map { "\($0.position.sideToMove.name) to move" } ?? ""
    }

    @ViewBuilder
    private func lines(_ analysis: EngineAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(analysis.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(line.score.displayString)
                        .font(Theme.monoDigits(13))
                        .frame(width: 58, alignment: .leading)
                        .foregroundStyle(line.multipv == 1 ? Theme.accent : .secondary)
                    Text(line.pvSAN.prefix(8).joined(separator: " "))
                        .font(.system(size: 14, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Line \(line.multipv): \(line.pvSAN.prefix(6).joined(separator: ", ")). \(line.score.spokenDescription)")
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                session.perform(.analyzeCurrentPosition)
            } label: {
                if case .searching(let depth) = coordinator.status {
                    Label(depth > 0 ? "Depth \(depth)" : "Analyzing", systemImage: "hourglass")
                } else {
                    Label("Analyze", systemImage: "sparkle.magnifyingglass")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut("a", modifiers: [])
            if session.isPuzzleWaitingForMove {
                IconButton("eye", label: "Reveal answer") { session.revealPuzzleAnswer() }
            }
            IconButton("speaker.wave.2", label: "Repeat recommendation") { session.perform(.repeatRecommendation) }
                .keyboardShortcut("r", modifiers: [])
            IconButton(session.settings.speech.isMuted ? "speaker.slash" : "speaker.wave.3",
                       label: session.settings.speech.isMuted ? "Unmute" : "Mute",
                       tint: session.settings.speech.isMuted ? Theme.warning : .primary) {
                session.perform(.toggleAudio)
            }
            .keyboardShortcut("m", modifiers: [])
        }
    }

    @ViewBuilder
    private func engineDetails(_ a: EngineAnalysis) -> some View {
        let fmt = { (n: Int) in n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : String(format: "%.0fk", Double(n) / 1e3) }
        HStack(spacing: 14) {
            detail("Depth", "\(a.depth)")
            detail("Nodes", fmt(a.nodes))
            detail("Speed", fmt(a.nodesPerSecond) + "/s")
            detail("Time", "\(a.elapsedMilliseconds) ms")
            detail("State", "#\(a.stateID)")
        }
        .font(Theme.monoDigits(11, weight: .regular))
        .foregroundStyle(.secondary)
    }

    private func detail(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption2).foregroundStyle(.tertiary)
            Text(v)
        }
    }
}
