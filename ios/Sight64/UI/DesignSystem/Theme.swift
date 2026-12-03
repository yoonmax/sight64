import SwiftUI
import Sight64Core

/// sight64 design tokens. Restrained: one accent, neutral surfaces,
/// typography does the hierarchy.
public enum Theme {
    // Accent: a cool signal teal used for the recommendation and live state only.
    public static let accent = Color(red: 0.29, green: 0.82, blue: 0.76)
    public static let accentSoft = accent.opacity(0.18)
    public static let warning = Color(red: 0.98, green: 0.72, blue: 0.29)
    public static let danger = Color(red: 0.96, green: 0.40, blue: 0.42)

    // Board: warm stone and slate-green, legible in both appearances.
    public static let lightSquare = Color(red: 0.89, green: 0.87, blue: 0.82)
    public static let darkSquare = Color(red: 0.47, green: 0.55, blue: 0.50)
    public static let lastMove = Color(red: 0.98, green: 0.84, blue: 0.40).opacity(0.42)
    public static let uncertain = Color(red: 0.98, green: 0.60, blue: 0.29)

    public static let cornerRadius: CGFloat = 18
    public static let spacing: CGFloat = 16

    public static func monoDigits(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

/// The lowercase wordmark. "64" carries the accent.
public struct Wordmark: View {
    var size: CGFloat
    public init(size: CGFloat = 34) { self.size = size }
    public var body: some View {
        HStack(spacing: 0) {
            Text("sight").foregroundStyle(.primary)
            Text("64").foregroundStyle(Theme.accent)
        }
        .font(.system(size: size, weight: .semibold, design: .rounded))
        .tracking(-0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("sight64")
    }
}

/// The logo mark: a 2×2 checker whose lower-right square is an open aperture.
public struct LogoMark: View {
    var size: CGFloat
    public init(size: CGFloat = 44) { self.size = size }
    public var body: some View {
        let s = size / 2
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: size * 0.22).fill(.primary.opacity(0.08))
            Path { p in
                p.addRoundedRect(in: CGRect(x: 0, y: 0, width: s, height: s), cornerSize: CGSize(width: s * 0.3, height: s * 0.3))
                p.addRoundedRect(in: CGRect(x: s, y: s, width: s, height: s), cornerSize: CGSize(width: s * 0.3, height: s * 0.3))
            }
            .fill(.primary)
            Circle()
                .strokeBorder(Theme.accent, lineWidth: size * 0.07)
                .frame(width: s * 0.62, height: s * 0.62)
                .offset(x: s + s * 0.19, y: s * 0.19)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A subtle glass panel.
public struct GlassPanel: ViewModifier {
    var padding: CGFloat
    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 1)
            )
    }
}

public extension View {
    func glassPanel(padding: CGFloat = Theme.spacing) -> some View { modifier(GlassPanel(padding: padding)) }
}

/// Large, thumb-reachable primary action.
public struct PrimaryButtonStyle: ButtonStyle {
    var prominent: Bool
    public init(prominent: Bool = true) { self.prominent = prominent }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(prominent ? Color.black : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(prominent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.thinMaterial))
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Small round icon button with a ≥44pt hit target.
public struct IconButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .primary
    let action: () -> Void
    public init(_ systemImage: String, label: String, tint: Color = .primary, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.tint = tint
        self.action = action
    }
    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 46, height: 46)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Status capsule: icon + text, never colour alone.
public struct StatusPill: View {
    let text: String
    let systemImage: String
    let tint: Color
    public init(_ text: String, systemImage: String, tint: Color) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }
    public var body: some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 1))
            .accessibilityElement(children: .combine)
    }
}

public extension TrackingState {
    var tint: Color {
        switch self {
        case .stable, .positionConfirmed: Theme.accent
        case .noBoard, .positionUncertain: Theme.danger
        default: Theme.warning
        }
    }

    var systemImage: String {
        switch self {
        case .noBoard: "viewfinder"
        case .detecting: "viewfinder.circle"
        case .calibrating: "checkmark.circle"
        case .stable: "dot.radiowaves.left.and.right"
        case .occluded: "hand.raised"
        case .moveInProgress: "hourglass"
        case .verifyingMove: "sparkle.magnifyingglass"
        case .positionConfirmed: "checkmark.seal"
        case .positionUncertain: "exclamationmark.triangle"
        }
    }
}

/// Offscreen rendering (documentation screenshots) can't draw AppKit/UIKit
/// scroll views, so screens use this container: a ScrollView normally, a
/// plain stack when `\.isStaticRender` is set.
public struct AdaptiveScroll<Content: View>: View {
    @Environment(\.isStaticRender) private var isStatic
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        if isStatic { VStack(spacing: 0) { content; Spacer(minLength: 0) } } else { ScrollView { content } }
    }
}

private struct StaticRenderKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    var isStaticRender: Bool {
        get { self[StaticRenderKey.self] }
        set { self[StaticRenderKey.self] = newValue }
    }
}

/// A pure-SwiftUI segmented control (consistent on iOS and macOS, large
/// touch targets, VoiceOver exposes each option as a selectable button).
public struct ChipPicker<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    public init(_ options: [(Value, String)], selection: Binding<Value>) {
        self.options = options
        _selection = selection
    }
    public var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { i in
                let (value, title) = options[i]
                let selected = value == selection
                Button { selection = value } label: {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .background(selected ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A pill toggle used for castling rights and similar on/off chips.
public struct ChipToggle: View {
    let title: String
    @Binding var isOn: Bool
    var enabled: Bool
    public init(_ title: String, isOn: Binding<Bool>, enabled: Bool = true) {
        self.title = title
        _isOn = isOn
        self.enabled = enabled
    }
    public var body: some View {
        Button { isOn.toggle() } label: {
            Label(title, systemImage: isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(isOn ? Theme.accent : .secondary)
                .background(Color.primary.opacity(isOn ? 0.1 : 0.05), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityValue(isOn ? "on" : "off")
    }
}
