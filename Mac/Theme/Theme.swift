import AppKit
import SwiftUI

/// Every user-facing string goes through here, so it is in the String Catalog.
func L(_ key: String.LocalizationValue) -> String { String(localized: key) }

// MARK: - Colours, from Cerea's tokens.css

private func srgb(_ hex: UInt32, _ alpha: Double) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// Light and dark, and the same with Increase Contrast on.
private func token(_ light: UInt32, _ dark: UInt32, alpha: (Double, Double) = (1, 1),
                   high: (UInt32, UInt32)? = nil, highAlpha: (Double, Double)? = nil) -> NSColor {
    NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
        let isHigh = Palette.forceHighContrast || match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
        let a = isHigh ? (highAlpha ?? alpha) : alpha
        let hex = isHigh ? (high ?? (light, dark)) : (light, dark)
        return srgb(isDark ? hex.1 : hex.0, isDark ? a.1 : a.0)
    }
}

enum Palette {
    /// Only for pictures: AppKit does not let an app switch Increase Contrast on for itself.
    nonisolated(unsafe) static var forceHighContrast = false
    static let page = token(0xfafafa, 0x121212, high: (0xffffff, 0x000000))
    static let surface = token(0xffffff, 0x1c1c1c, high: (0xffffff, 0x0a0a0a))
    static let sunken = token(0xf2f2f2, 0x0a0a0a, high: (0xf2f2f2, 0x000000))
    static let bubble = token(0xefefef, 0x262626, high: (0xe8e8e8, 0x1f1f1f))
    static let line = token(0xe5e5e5, 0x2e2e2e, high: (0x737373, 0x8a8a8a))
    static let sidebarContrast = token(0xf0efed, 0x21201e, high: (0xececec, 0x1a1a1a))
    static let lineStrong = token(0xa3a3a3, 0x525252, high: (0x404040, 0xbdbdbd))
    static let hover = token(0x0a0a0a, 0xffffff, alpha: (0.05, 0.06), highAlpha: (0.1, 0.14))
    static let selected = token(0x0a0a0a, 0xffffff, alpha: (0.09, 0.11), highAlpha: (0.18, 0.24))
    static let ink = token(0x0a0a0a, 0xf5f5f5, high: (0x000000, 0xffffff))
    static let inkMuted = token(0x454545, 0xb0b0b0, high: (0x1f1f1f, 0xe5e5e5))
    static let inkFaint = token(0x6b6b6b, 0x8f8f8f, high: (0x383838, 0xc7c7c7))
    static let accent = token(0x1d4ed8, 0x60a5fa, high: (0x1e3a8a, 0x93c5fd))
    // With more contrast it moves away from the page: darker in light, lighter in dark.
    static let accentSolid = token(0x2563eb, 0x2563eb, high: (0x1e40af, 0x93c5fd))
    /// What is written on the solid blue.
    static let onSolid = token(0xffffff, 0xffffff, high: (0xffffff, 0x000000))
    static let ok = token(0x15803d, 0x4ade80, high: (0x14532d, 0x86efac))
    static let warn = token(0xb45309, 0xfbbf24, high: (0x78350f, 0xfde68a))
    static let warnSubtle = token(0xfef3c7, 0x3a2503)
    static let danger = token(0xb91c1c, 0xf87171, high: (0x7f1d1d, 0xfca5a5))
    static let dangerSubtle = token(0xfef2f2, 0x2a0d0d)
    // Code
    static let codeKeyword = token(0x8b2fc9, 0xd2a8ff)
    static let codeString = token(0x0f7b3a, 0x7ee787)
    static let codeNumber = token(0xa24b00, 0xffb86b)
    static let codeName = token(0x1d4ed8, 0x79c0ff)
    static let codeComment = token(0x6b6b6b, 0x8b949e)
}

extension Color {
    static let page = Color(nsColor: Palette.page)
    static let surface = Color(nsColor: Palette.surface)
    static let sunken = Color(nsColor: Palette.sunken)
    static let bubble = Color(nsColor: Palette.bubble)
    static let line = Color(nsColor: Palette.line)
    static let lineStrong = Color(nsColor: Palette.lineStrong)
    static let sidebarContrast = Color(nsColor: Palette.sidebarContrast)
    static let hoverFill = Color(nsColor: Palette.hover)
    static let selectedFill = Color(nsColor: Palette.selected)
    static let ink = Color(nsColor: Palette.ink)
    static let inkMuted = Color(nsColor: Palette.inkMuted)
    static let inkFaint = Color(nsColor: Palette.inkFaint)
    static let brand = Color(nsColor: Palette.accent)
    static let brandSolid = Color(nsColor: Palette.accentSolid)
    static let onSolid = Color(nsColor: Palette.onSolid)
    static let ok = Color(nsColor: Palette.ok)
    static let warn = Color(nsColor: Palette.warn)
    static let warnSubtle = Color(nsColor: Palette.warnSubtle)
    static let danger = Color(nsColor: Palette.danger)
    static let dangerSubtle = Color(nsColor: Palette.dangerSubtle)
}

// MARK: - Text size

/// macOS has no system text size for apps, so Cerea has its own (View menu and Settings).
enum TextSize: Int, CaseIterable {
    case small, normal, large, larger, largest
    var scale: CGFloat { [0.9, 1, 1.15, 1.3, 1.5][rawValue] }
    var label: String {
        switch self {
        case .small: L("Small")
        case .normal: L("Default")
        case .large: L("Large")
        case .larger: L("Larger")
        case .largest: L("Largest")
        }
    }
}

private struct TextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

private struct ScaledFont: ViewModifier {
    @Environment(\.textScale) private var scale
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    func body(content: Content) -> some View {
        content.font(.system(size: (size * scale).rounded(), weight: weight, design: design))
    }
}

extension View {
    /// The type scale: 11 captions, 12 secondary, 13 controls, 14 reading, 16 and up headings.
    func textFont(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}

// MARK: - Shapes

enum Radius {
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let bubble: CGFloat = 16
    static let composer: CGFloat = 20
}

/// The reading column.
enum Metrics {
    static let column: CGFloat = 720
    static let gutter: CGFloat = 24
    /// What a Resources or Tools page shows is this wide at most: its lists and its forms alike.
    static let settingsPage: CGFloat = 720
}

extension View {
    /// A bordered card on the page.
    func card(radius: CGFloat = Radius.lg, fill: Color = .surface, stroke: Color = .line) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }
}

// MARK: - Buttons

/// A small square button that shows a hover fill: message actions, copy, composer tools.
struct QuietButtonStyle: ButtonStyle {
    var round = false
    func makeBody(configuration: Configuration) -> some View {
        Quiet(configuration: configuration, round: round)
    }
    private struct Quiet: View {
        let configuration: Configuration
        let round: Bool
        @State private var over = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(enabled ? (over ? Color.ink : Color.inkMuted) : Color.inkFaint.opacity(0.5))
                .background(configuration.isPressed ? Color.selectedFill : over && enabled ? Color.hoverFill : .clear,
                            in: RoundedRectangle(cornerRadius: round ? 100 : Radius.sm, style: .continuous))
                .contentShape(Rectangle())
                .onHover { over = $0 }
        }
    }
}

/// An icon button with a name for VoiceOver and the tooltip.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 12
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).textFont(size, .medium).frame(width: size + 14, height: size + 12)
        }
        .buttonStyle(QuietButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A status dot that breathes while something runs, and holds still with Reduce Motion.
struct LiveDot: View {
    // The text blue: it stands out on a selected row in both looks.
    var color: Color = .brand
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false
    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .opacity(dim ? 0.35 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true }
            }
    }
}

/// A button with words that grows with the text size, which the system's buttons do not.
struct AppButtonStyle: ButtonStyle {
    enum Kind { case primary, plain, deny }
    var kind = Kind.plain
    var wide = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind, wide: wide) }

    private struct Face: View {
        let configuration: Configuration
        let kind: Kind
        let wide: Bool
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            // The main action stays the filled one, dimmed while it can't be pressed.
            let primary = kind == .primary
            configuration.label
                .textFont(13, .medium)
                .foregroundStyle(primary ? .onSolid : !enabled ? Color.inkFaint : kind == .deny ? .danger : .ink)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: wide ? .infinity : nil)
                .background(primary ? Color.brandSolid : Color.surface, in: shape)
                .background(Color.surface, in: shape)
                .overlay(shape.fill(configuration.isPressed ? Color.selectedFill : over && enabled ? Color.hoverFill : .clear))
                .overlay(shape.strokeBorder(primary ? Color.clear : Color.lineStrong.opacity(0.6)))
                .contentShape(shape)
                .opacity(primary && !enabled ? 0.45 : 1)
                .onHover { over = $0 }
        }
    }
}
