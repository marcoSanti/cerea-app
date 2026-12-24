import SwiftUI
import UIKit

/// Cerea's look, taken from the web app's `tokens.css`: neutral greys, one blue accent, light and dark.
extension Color {
    init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        func rgb(_ h: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((h >> 16) & 0xff) / 255, CGFloat((h >> 8) & 0xff) / 255, CGFloat(h & 0xff) / 255)
        }
        self.init(UIColor { t in
            let isDark = t.userInterfaceStyle == .dark
            let (r, g, b) = rgb(isDark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    static let pageBg      = Color(light: 0xfafafa, dark: 0x0a0a0a)
    static let surface     = Color(light: 0xffffff, dark: 0x1a1a1a)
    static let raised      = Color(light: 0xffffff, dark: 0x2e2e2e)
    static let sunken      = Color(light: 0xf5f5f5, dark: 0x121212)
    static let line        = Color(light: 0xe5e5e5, dark: 0x2e2e2e)
    static let lineStrong  = Color(light: 0xa3a3a3, dark: 0x454545)
    static let hoverFill   = Color(light: 0x0a0a0a, dark: 0xffffff, lightAlpha: 0.05, darkAlpha: 0.06)
    static let selectedFill = Color(light: 0x0a0a0a, dark: 0xffffff, lightAlpha: 0.08, darkAlpha: 0.10)
    static let ink         = Color(light: 0x0a0a0a, dark: 0xf5f5f5)
    static let inkMuted    = Color(light: 0x454545, dark: 0xa3a3a3)
    static let inkFaint    = Color(light: 0x6b6b6b, dark: 0x8a8a8a)
    static let brand       = Color(light: 0x1d4ed8, dark: 0x60a5fa)      // accent as text and links
    static let brandSolid  = Color(light: 0x2563eb, dark: 0x2563eb)      // accent as a fill
    static let brandSubtle = Color(light: 0xdbeafe, dark: 0x172554)
    static let ok          = Color(light: 0x15803d, dark: 0x4ade80)
    static let warn        = Color(light: 0xb45309, dark: 0xfbbf24)
    static let danger      = Color(light: 0xb91c1c, dark: 0xf87171)
}

enum Radius { static let sm: CGFloat = 6, md: CGFloat = 8, lg: CGFloat = 12, xl: CGFloat = 16, xxl: CGFloat = 24, card: CGFloat = 24 }

extension View {
    /// The one lift the web app uses for what a screen is about (the composer, a card).
    func liftedShadow() -> some View {
        shadow(color: Color.black.opacity(0.05), radius: 1, y: 1).shadow(color: Color.black.opacity(0.06), radius: 8, y: 2)
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}
