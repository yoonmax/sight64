import SwiftUI
import Sight64Core

/// Fast manual correction: tap a square, pick a piece. Also collects the
/// state a photo can't show — side to move, castling, en passant — and the
/// board orientation. Nothing is analysed until this is confirmed.
public struct BoardEditorView: View {
    public enum Mode: Sendable { case calibration, manual }

    let mode: Mode
    let proposal: CalibrationProposal?
    let onConfirm: (ChessPosition, BoardOrientation) async throws -> Void
    let onCancel: () -> Void
    var advanced = false

    @State private var placement: BoardPlacement
    @State private var selected: Square?
    @State private var sideToMove: PieceColor?
    @State private var castling: CastlingRights
    @State private var enPassant: Square?
    @State private var orientation: BoardOrientation
    @State private var orientationConfirmed: Bool
    @State private var corrected: Set<Square> = []
    @State private var fenText = ""
    @State private var error: String?

    public init(mode: Mode, proposal: CalibrationProposal?, initial: ChessPosition? = nil, defaultOrientation: BoardOrientation = .whiteAtBottom,
         advanced: Bool = false, onConfirm: @escaping (ChessPosition, BoardOrientation) async throws -> Void, onCancel: @escaping () -> Void) {
        self.mode = mode
        self.proposal = proposal
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.advanced = advanced
        let placement = proposal?.placement ?? initial?.placement ?? .standardStart
        _placement = State(initialValue: placement)
        let standard = placement == .standardStart
        _sideToMove = State(initialValue: initial?.sideToMove ?? (standard ? .white : nil))
        _castling = State(initialValue: initial?.castling ?? (standard ? .all : []))
        _enPassant = State(initialValue: initial?.enPassant)
        let estimate = proposal?.orientation
        _orientation = State(initialValue: estimate?.orientation ?? defaultOrientation)
        // Orientation counts as confirmed only when the estimate is confident.
        _orientationConfirmed = State(initialValue: mode == .manual || (estimate?.confidence ?? 0) >= 0.9)
    }

    private var uncertain: Set<Square> {
        Set(proposal?.confidence?.uncertainSquares ?? []).subtracting(corrected)
    }

    private var position: ChessPosition? {
        guard let side = sideToMove else { return nil }
        return ChessPosition(placement: placement, sideToMove: side, castling: castling, enPassant: enPassant)
    }

    private var issues: [String] {
        var out: [String] = []
        if sideToMove == nil { out.append("Choose whose move it is.") }
        if mode == .calibration && !orientationConfirmed { out.append("Confirm which side White is on.") }
        if let p = position { out += FENManager.issues(in: p).map(\.description) }
        return out
    }

    public var body: some View {
        AdaptiveScroll {
            VStack(alignment: .leading, spacing: 18) {
                header
                BoardView(placement: placement, whiteAtBottom: true,
                          highlights: BoardHighlights(selected: selected, uncertain: uncertain, corrected: corrected)) { square in
                    selected = selected == square ? nil : square
                }
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
                if let selected { palette(for: selected) }
                if mode == .calibration { orientationSection }
                stateSection
                if advanced { fenSection }
                if !issues.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(issues, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.callout) }
                    }
                    .foregroundStyle(Theme.warning)
                }
                if let error { Text(error).foregroundStyle(Theme.danger).font(.callout) }
                HStack {
                    Button("Cancel", action: onCancel).buttonStyle(PrimaryButtonStyle(prominent: false))
                    Button(mode == .calibration ? "Confirm position" : "Use position") {
                        guard let p = position else { return }
                        Task {
                            do { try await onConfirm(p, orientation) } catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!issues.isEmpty)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(mode == .calibration ? "Check the position" : "Set up a position")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            if let p = proposal {
                let pct = Int((p.confidence?.boardConfidence ?? 0) * 100)
                Text("\(p.modelName) is \(pct)% sure of the whole board. Tap any square to fix it.")
                    .font(.callout).foregroundStyle(.secondary)
                if !uncertain.isEmpty {
                    Label("\(uncertain.count) square\(uncertain.count == 1 ? "" : "s") to check", systemImage: "questionmark.square.dashed")
                        .font(.callout.weight(.semibold)).foregroundStyle(Theme.uncertain)
                }
            } else {
                Text("Tap a square, then choose a piece.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func palette(for square: Square) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(square.name.uppercased())").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            ForEach(PieceColor.allCases, id: \.self) { color in
                HStack(spacing: 6) {
                    ForEach([PieceKind.king, .queen, .rook, .bishop, .knight, .pawn], id: \.self) { kind in
                        Button { set(square, Piece(color, kind)) } label: {
                            PieceGlyph(Piece(color, kind), size: 40)
                                .frame(width: 46, height: 46)
                                .background(placement[square] == Piece(color, kind) ? Theme.accentSoft : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(color.name) \(kind.name)")
                    }
                }
            }
            Button { set(square, nil) } label: { Label("Clear square", systemImage: "xmark.square") }
                .buttonStyle(PrimaryButtonStyle(prominent: false))
        }
        .glassPanel(padding: 12)
    }

    private func set(_ square: Square, _ piece: Piece?) {
        placement[square] = piece
        corrected.insert(square)
        castling = castling.intersection(FENManager.plausibleCastlingRights(for: placement))
    }

    private var orientationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Board orientation").font(.headline)
            if let est = proposal?.orientation {
                Text("Detected: \(est.orientation.description) (\(Int(est.confidence * 100))% from \(est.cues.joined(separator: ", ")))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ChipPicker([(0, "Bottom"), (1, "Left"), (2, "Top"), (3, "Right")], selection: Binding(get: { orientation.rotation }, set: {
                orientation = BoardOrientation(rotation: $0)
                orientationConfirmed = true
            }))
            .accessibilityLabel("White is at")
            if !orientationConfirmed {
                Button { orientationConfirmed = true } label: { Label("Orientation is correct", systemImage: "checkmark") }
                    .buttonStyle(PrimaryButtonStyle(prominent: false))
            }
        }
        .glassPanel(padding: 14)
    }

    private var stateSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Game state").font(.headline)
            ChipPicker([(PieceColor?.some(.white), "White to move"), (PieceColor?.some(.black), "Black to move")], selection: $sideToMove)
            VStack(alignment: .leading, spacing: 6) {
                Text("Castling still possible").font(.subheadline).foregroundStyle(.secondary)
                let plausible = FENManager.plausibleCastlingRights(for: placement)
                HStack {
                    castleToggle("White O-O", .whiteKingside, plausible)
                    castleToggle("White O-O-O", .whiteQueenside, plausible)
                }
                HStack {
                    castleToggle("Black O-O", .blackKingside, plausible)
                    castleToggle("Black O-O-O", .blackQueenside, plausible)
                }
                Text("A camera can't see whether a king or rook has moved before — set these from the game.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .glassPanel(padding: 14)
    }

    private func castleToggle(_ title: String, _ right: CastlingRights, _ plausible: CastlingRights) -> some View {
        ChipToggle(title, isOn: Binding(get: { castling.contains(right) }, set: { on in
            if on { castling.insert(right) } else { castling.remove(right) }
        }), enabled: plausible.contains(right))
    }

    private var fenSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FEN").font(.headline)
            Text(position?.fen ?? placement.fen + " ? …").font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            HStack {
                TextField("Paste FEN", text: $fenText).textFieldStyle(.roundedBorder).font(.system(.footnote, design: .monospaced))
                Button("Load") {
                    do {
                        let p = try ChessPosition(fen: fenText)
                        placement = p.placement
                        sideToMove = p.sideToMove
                        castling = p.castling
                        enPassant = p.enPassant
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .glassPanel(padding: 14)
    }
}
