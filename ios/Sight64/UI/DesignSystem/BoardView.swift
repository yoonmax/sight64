import SwiftUI
import Sight64Core

/// A chess piece drawn from Unicode chess glyphs (text presentation),
/// filled and outlined so both colours read on both square shades.
public struct PieceGlyph: View {
    let piece: Piece
    let size: CGFloat

    public init(_ piece: Piece, size: CGFloat) {
        self.piece = piece
        self.size = size
    }

    static func filled(_ kind: PieceKind) -> String {
        switch kind {
        case .king: "\u{265A}"
        case .queen: "\u{265B}"
        case .rook: "\u{265C}"
        case .bishop: "\u{265D}"
        case .knight: "\u{265E}"
        case .pawn: "\u{265F}"
        }
    }

    static func outline(_ kind: PieceKind) -> String {
        switch kind {
        case .king: "\u{2654}"
        case .queen: "\u{2655}"
        case .rook: "\u{2656}"
        case .bishop: "\u{2657}"
        case .knight: "\u{2658}"
        case .pawn: "\u{2659}"
        }
    }

    public var body: some View {
        let font = Font.system(size: size * 0.82)
        ZStack {
            Text(Self.filled(piece.kind) + "\u{FE0E}")
                .font(font)
                .foregroundStyle(piece.color == .white ? Color(white: 0.98) : Color(white: 0.12))
            Text(Self.outline(piece.kind) + "\u{FE0E}")
                .font(font)
                .foregroundStyle(piece.color == .white ? Color(white: 0.10) : Color(white: 0.12))
        }
        .shadow(color: .black.opacity(0.25), radius: size * 0.03, y: size * 0.02)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

public struct BoardHighlights: Equatable {
    public var lastMove: Move?
    public var suggestion: Move?
    public var selected: Square?
    public var uncertain: Set<Square> = []
    public var corrected: Set<Square> = []
    public var legalTargets: Set<Square> = []
    public init(lastMove: Move? = nil, suggestion: Move? = nil, selected: Square? = nil, uncertain: Set<Square> = [],
                corrected: Set<Square> = [], legalTargets: Set<Square> = []) {
        self.lastMove = lastMove
        self.suggestion = suggestion
        self.selected = selected
        self.uncertain = uncertain
        self.corrected = corrected
        self.legalTargets = legalTargets
    }
}

/// The digital board. Coordinates are drawn on the edge squares; the
/// suggested move is an arrow plus highlighted source/destination squares.
public struct BoardView: View {
    let placement: BoardPlacement
    let whiteAtBottom: Bool
    let highlights: BoardHighlights
    let onTap: ((Square) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(placement: BoardPlacement, whiteAtBottom: Bool = true, highlights: BoardHighlights = BoardHighlights(),
                onTap: ((Square) -> Void)? = nil) {
        self.placement = placement
        self.whiteAtBottom = whiteAtBottom
        self.highlights = highlights
        self.onTap = onTap
    }

    func square(row: Int, column: Int) -> Square {
        whiteAtBottom ? Square(file: column, rank: 7 - row) : Square(file: 7 - column, rank: row)
    }

    func center(of s: Square, cell: CGFloat) -> CGPoint {
        let col = whiteAtBottom ? s.file : 7 - s.file
        let row = whiteAtBottom ? 7 - s.rank : s.rank
        return CGPoint(x: (CGFloat(col) + 0.5) * cell, y: (CGFloat(row) + 0.5) * cell)
    }

    public var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let cell = side / 8
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<8, id: \.self) { col in
                                squareView(square(row: row, column: col), row: row, col: col, cell: cell)
                            }
                        }
                    }
                }
                if let s = highlights.suggestion {
                    MoveArrow(from: center(of: s.from, cell: cell), to: center(of: s.to, cell: cell), width: cell * 0.17)
                        .fill(Theme.accent.opacity(0.85))
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: highlights)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chess board")
    }

    @ViewBuilder
    private func squareView(_ s: Square, row: Int, col: Int, cell: CGFloat) -> some View {
        let piece = placement[s]
        ZStack {
            Rectangle().fill(s.isLight ? Theme.lightSquare : Theme.darkSquare)
            if highlights.lastMove.map({ $0.from == s || $0.to == s }) == true {
                Rectangle().fill(Theme.lastMove)
            }
            if highlights.suggestion.map({ $0.from == s || $0.to == s }) == true {
                Rectangle().fill(Theme.accent.opacity(0.28))
            }
            if highlights.selected == s {
                Rectangle().strokeBorder(Theme.accent, lineWidth: 3)
            }
            if highlights.uncertain.contains(s) {
                Rectangle().strokeBorder(Theme.uncertain, style: StrokeStyle(lineWidth: 2.5, dash: [5, 3]))
                Image(systemName: "questionmark")
                    .font(.system(size: cell * 0.2, weight: .bold))
                    .foregroundStyle(Theme.uncertain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(cell * 0.05)
            }
            if highlights.corrected.contains(s) {
                Image(systemName: "pencil")
                    .font(.system(size: cell * 0.18, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(cell * 0.05)
            }
            if highlights.legalTargets.contains(s) {
                Circle().fill(Color.black.opacity(0.22)).frame(width: cell * 0.28, height: cell * 0.28)
            }
            if let piece { PieceGlyph(piece, size: cell) }
            coordinateLabels(s, row: row, col: col, cell: cell)
        }
        .frame(width: cell, height: cell)
        .contentShape(Rectangle())
        .onTapGesture { onTap?(s) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(s, piece))
        .accessibilityAddTraits(onTap == nil ? [] : .isButton)
    }

    @ViewBuilder
    private func coordinateLabels(_ s: Square, row: Int, col: Int, cell: CGFloat) -> some View {
        let color = s.isLight ? Theme.darkSquare : Theme.lightSquare
        if col == 0 {
            Text("\(s.rank + 1)")
                .font(.system(size: cell * 0.18, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(cell * 0.05)
        }
        if row == 7 {
            Text(String(s.fileLetter))
                .font(.system(size: cell * 0.18, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(cell * 0.05)
        }
    }

    private func accessibilityText(_ s: Square, _ piece: Piece?) -> String {
        var text = "\(s.name), \(piece?.name ?? "empty")"
        if highlights.suggestion?.from == s { text += ", suggested move starts here" }
        if highlights.suggestion?.to == s { text += ", suggested move ends here" }
        if highlights.uncertain.contains(s) { text += ", uncertain" }
        return text
    }
}

/// An arrow shape from one point to another.
public struct MoveArrow: Shape {
    var from: CGPoint
    var to: CGPoint
    var width: CGFloat

    public func path(in rect: CGRect) -> Path {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = max(1, sqrt(dx * dx + dy * dy))
        let ux = dx / length, uy = dy / length
        let head = width * 2.6
        let shaftEnd = CGPoint(x: to.x - ux * head, y: to.y - uy * head)
        let nx = -uy, ny = ux
        var p = Path()
        p.move(to: CGPoint(x: from.x + nx * width / 2, y: from.y + ny * width / 2))
        p.addLine(to: CGPoint(x: shaftEnd.x + nx * width / 2, y: shaftEnd.y + ny * width / 2))
        p.addLine(to: CGPoint(x: shaftEnd.x + nx * width * 1.4, y: shaftEnd.y + ny * width * 1.4))
        p.addLine(to: to)
        p.addLine(to: CGPoint(x: shaftEnd.x - nx * width * 1.4, y: shaftEnd.y - ny * width * 1.4))
        p.addLine(to: CGPoint(x: shaftEnd.x - nx * width / 2, y: shaftEnd.y - ny * width / 2))
        p.addLine(to: CGPoint(x: from.x - nx * width / 2, y: from.y - ny * width / 2))
        p.closeSubpath()
        return p
    }
}

/// Evaluation bar. The label states the score and who is better in text, so
/// colour is never the only signal.
public struct EvaluationBar: View {
    let score: EngineScore?
    let wdl: WinDrawLoss?
    var vertical: Bool = false

    public init(score: EngineScore?, wdl: WinDrawLoss? = nil, vertical: Bool = false) {
        self.score = score
        self.wdl = wdl
        self.vertical = vertical
    }

    var whiteShare: Double {
        if let wdl { return (Double(wdl.win) + Double(wdl.draw) / 2) / 1000 }
        return score?.whiteExpectation ?? 0.5
    }

    public var body: some View {
        GeometryReader { geo in
            let share = min(max(whiteShare, 0.02), 0.98)
            ZStack(alignment: vertical ? .bottom : .leading) {
                Rectangle().fill(Color(white: 0.16))
                Rectangle().fill(Color(white: 0.94))
                    .frame(width: vertical ? nil : geo.size.width * share, height: vertical ? geo.size.height * share : nil)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .animation(.easeInOut(duration: 0.35), value: share)
        }
        .frame(width: vertical ? 10 : nil, height: vertical ? nil : 10)
        .accessibilityElement()
        .accessibilityLabel("Evaluation")
        .accessibilityValue(score?.spokenDescription ?? "not available")
    }
}
