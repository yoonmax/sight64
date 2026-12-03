import SwiftUI
import Sight64Core

/// The one screen used during play: camera, reconstructed board and the
/// recommendation, with the primary actions in thumb reach.
public struct SessionView: View {
    @Bindable var session: SessionController
    @State private var editingCorners = false
    @State private var showEditor = false
    @State private var showDiagnostics = false
    @State private var selected: Square?
    @Environment(\.isStaticRender) private var isStatic

    public init(session: SessionController) { self.session = session }

    public var body: some View {
        AdaptiveScroll {
            VStack(spacing: 14) {
                statusBar
                if session.sourceKind != nil && !session.isManualBoard {
                    CameraStageView(session: session, editingCorners: $editingCorners)
                        .frame(height: 300)
                    if let video = session.currentSource as? VideoFrameSource { VideoControls(source: video) }
                    cameraActions
                }
                if session.settings.developerMode || session.sourceKind == .mockMetaGlasses {
                    SimulatedGlassesPanel(session: session)
                }
                boardSection
                AnalysisPanel(session: session)
                if showDiagnostics || session.settings.developerMode { DiagnosticsPanel(session: session) }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .sheet(isPresented: Binding(get: { session.proposal != nil && !editingCorners }, set: { if !$0 { session.perform(.requestRecalibration) } })) {
            if let proposal = session.proposal {
                BoardEditorView(mode: .calibration, proposal: proposal,
                                defaultOrientation: session.settings.defaultOrientation == .blackAtBottom ? .blackAtBottom : .whiteAtBottom,
                                advanced: session.settings.advancedMode,
                                onConfirm: { p, o in try await session.confirmPosition(p, orientation: o) },
                                onCancel: { session.perform(.requestRecalibration) })
                    .presentationDetents([.large])
            }
        }
        .sheet(isPresented: $showEditor) {
            BoardEditorView(mode: .manual, proposal: nil, initial: session.game.currentPosition, advanced: session.settings.advancedMode,
                            onConfirm: { p, _ in
                                try session.setManualPosition(p)
                                showEditor = false
                            }, onCancel: { showEditor = false })
        }
        .sheet(item: Binding(get: { session.pendingReview }, set: { if $0 == nil { session.dismissReview() } })) { review in
            ReviewSheet(session: session, review: review)
                .presentationDetents([.medium, .large])
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if session.isManualBoard {
                StatusPill("Manual board", systemImage: "hand.tap", tint: Theme.accent)
            } else {
                StatusPill(session.trackingState.userMessage, systemImage: session.trackingState.systemImage, tint: session.trackingState.tint)
            }
            if let kind = session.sourceKind {
                StatusPill(session.sourceState.label, systemImage: kind.systemImage,
                           tint: session.sourceState.isActive ? .secondary : Theme.warning)
            }
            Spacer()
            if session.isPracticeActive {
                StatusPill("Practice", systemImage: "repeat", tint: Theme.accent)
            }
        }
    }

    private var cameraActions: some View {
        HStack(spacing: 10) {
            Button { Task { await session.recognizeNow() } } label: { Label("Read board", systemImage: "viewfinder") }
                .buttonStyle(PrimaryButtonStyle(prominent: session.coordinator.currentState == nil || session.trackingState == .calibrating))
            IconButton("crop", label: "Adjust board corners") { editingCorners.toggle() }
            IconButton("arrow.up.arrow.down", label: "Rotate board 180 degrees") { Task { await session.rotateOrientation() } }
            IconButton("arrow.counterclockwise", label: "Recalibrate") { session.perform(.requestRecalibration) }
                .keyboardShortcut("k", modifiers: [])
            if session.settings.allowDataCollection && session.coordinator.currentState != nil {
                IconButton("square.and.arrow.down", label: "Save example image") { Task { await session.saveExample() } }
            }
        }
    }

    private var boardSection: some View {
        let position = session.game.currentPosition
        let rec = session.visibleRecommendation
        let whiteAtBottom = session.settings.playerColor != .black
        let legal = selected.map { s in Set(position.legalMoves().filter { $0.from == s }.map(\.to)) } ?? []
        return VStack(spacing: 10) {
            HStack {
                Text("\(position.sideToMove.name) to move").font(.headline)
                if position.isInCheck { Text("Check").font(.headline).foregroundStyle(Theme.danger) }
                Spacer()
                Text("Move \(position.fullmoveNumber)").font(Theme.monoDigits(14, weight: .regular)).foregroundStyle(.secondary)
                if isStatic {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                } else { Menu {
                    Button { showEditor = true } label: { Label("Edit position", systemImage: "square.and.pencil") }
                    Button { Task { await session.undoLastMove() } } label: { Label("Undo last move", systemImage: "arrow.uturn.backward") }
                        .disabled(session.game.moves.isEmpty)
                    Button { session.startNewGame() ; try? session.setManualPosition(.standard) } label: { Label("New game", systemImage: "plus") }
                    Toggle(isOn: Binding(get: { session.isPracticeActive }, set: { session.setPracticeActive($0) })) {
                        Label("Practice analysis", systemImage: "repeat")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Board options") }
            }
            BoardView(placement: position.placement, whiteAtBottom: whiteAtBottom,
                      highlights: BoardHighlights(lastMove: session.game.moves.last?.move, suggestion: rec?.move,
                                                  selected: selected, legalTargets: legal)) { square in
                tap(square, in: position)
            }
            if let last = session.game.moves.last {
                HStack {
                    Text("Last: \(last.san)").font(.callout)
                    if let c = last.confidence { Text("· \(Int(c * 100))% sure").font(.callout).foregroundStyle(.secondary) }
                    Text(last.source == .vision ? "· camera" : "· manual").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .glassPanel(padding: 12)
    }

    /// Tap-to-move on the digital board (always legal; promotions default to a queen).
    private func tap(_ square: Square, in position: ChessPosition) {
        if let from = selected {
            let candidates = position.legalMoves().filter { $0.from == from && $0.to == square }
            if let move = candidates.first(where: { $0.promotion == nil || $0.promotion == .queen }) {
                session.playManualMove(move)
                selected = nil
                return
            }
        }
        selected = position[square]?.color == position.sideToMove ? square : nil
    }
}

/// Resolves an ambiguous or inconsistent camera observation.
struct ReviewSheet: View {
    @Bindable var session: SessionController
    let review: ReviewRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Position needs review", systemImage: "exclamationmark.triangle").font(.title3.weight(.bold))
                .foregroundStyle(Theme.warning)
            Text(review.reason).font(.callout)
            Text("Analysis is paused until the position is confirmed.").font(.callout).foregroundStyle(.secondary)
            ForEach(review.candidates.filter { !$0.moves.isEmpty }) { c in
                Button {
                    Task { await session.resolveReview(with: c) }
                } label: {
                    HStack {
                        Text(c.san.joined(separator: " ")).font(.system(size: 20, weight: .semibold, design: .rounded))
                        Spacer()
                        Text("\(Int(c.posterior * 100))%").font(Theme.monoDigits(14)).foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }
            Button("Nothing moved — keep the position") { session.dismissReview() }
                .buttonStyle(PrimaryButtonStyle(prominent: false))
            Button("Fix the board by hand") {
                session.dismissReview()
                session.perform(.requestRecalibration)
            }
            .buttonStyle(PrimaryButtonStyle(prominent: false))
        }
        .padding()
    }
}

struct VideoControls: View {
    let source: VideoFrameSource
    @State private var paused = false
    @State private var position = 0.0

    var body: some View {
        HStack(spacing: 10) {
            IconButton(paused ? "play.fill" : "pause.fill", label: paused ? "Play" : "Pause") {
                paused.toggle()
                source.setPaused(paused)
            }
            IconButton("forward.frame", label: "Step one frame") {
                paused = true
                source.setPaused(true)
                source.stepForward()
            }
            Slider(value: $position, in: 0...max(source.duration, 0.1)) { editing in
                if !editing { Task { try? await source.seek(to: position) } }
            }
            .accessibilityLabel("Video position")
            Text(String(format: "%.1fs", source.currentTime)).font(Theme.monoDigits(12, weight: .regular))
        }
        .glassPanel(padding: 10)
    }
}

/// Simulated glasses input — drives the same router the real Action Button uses.
struct SimulatedGlassesPanel: View {
    @Bindable var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Simulated glasses input", systemImage: "eyeglasses").font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                Button("Action Button") { session.simulatedInput.pressActionButton() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                Button("Capture ×1") { session.simulatedInput.inject(.captureButton(.shortPress, timestampMs: now)) }
                Button("Capture hold") { session.simulatedInput.inject(.captureButton(.hold, timestampMs: now)) }
                Button("Select") { session.simulatedInput.inject(.select(timestampMs: now)) }
            }
            .buttonStyle(.bordered)
            .font(.callout)
            if let (action, origin, date) = session.lastAction {
                Text("Last: \(action.title) ← \(origin), \(date.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .glassPanel(padding: 12)
    }

    private var now: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
}

/// Developer timings: every stage of the latest frame plus engine and speech.
struct DiagnosticsPanel: View {
    @Bindable var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Diagnostics").font(.subheadline.weight(.semibold))
            if let s = session.snapshot {
                let t = s.timings
                row("Frame", "#\(s.sequenceNumber) · \(Int(s.frameSize.width))×\(Int(s.frameSize.height))")
                if let tr = t.transfer { row("Capture → app", ms(tr)) }
                row("Queue wait", ms(t.queue))
                row("Convert", ms(t.conversion))
                row("Board detect", ms(t.detection) + " (\(s.detection?.method.rawValue ?? "none"))")
                row("Square analysis", ms(t.analysis))
                if let r = t.recognition { row("Recognition", ms(r)) }
                row("Pipeline total", ms(t.total))
                row("Scene motion", String(format: "%.3f · %d changed", s.sceneMotion, s.changedCells))
            }
            if let a = session.coordinator.analysis { row("Stockfish", "\(a.elapsedMilliseconds) ms · depth \(a.depth)") }
            if let l = session.speech.lastInitiationLatency { row("Speech start", ms(l)) }
            row("Stale results dropped", "\(session.coordinator.discardedStaleResults)")
            row("Speech suppressed", "\(session.speech.suppressedCount)")
            row("Audio route", AudioRouteManager.shared.summary)
        }
        .font(Theme.monoDigits(12, weight: .regular))
        .glassPanel(padding: 12)
    }

    private func ms(_ v: Double) -> String { String(format: "%.1f ms", v) }
    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v) }
    }
}
