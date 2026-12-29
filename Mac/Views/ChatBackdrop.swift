import CereaCore
import SwiftUI

/// What lies behind a chat or a session: the plain page, or the web interface's soft tints of the
/// accent. Messages, the composer and panels keep their own grounds. Off with Reduce Transparency
/// and Increase Contrast, as on the web. Only "Starlight" moves, and not with Reduce Motion.
struct ChatBackdrop: View {
    enum Choice: String, CaseIterable { case none, glow, bold, starlight }

    @AppStorage("chatBackground", store: AppDefaults.current) private var choice = Choice.none.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    #if DEBUG
    /// The pictures show it also on a Mac that asks for less transparency.
    nonisolated(unsafe) static var sample = false
    #else
    static let sample = false
    #endif

    var body: some View {
        ZStack {
            Color.page
            if let choice = Choice(rawValue: choice), choice != .none, !reduced || Self.sample, contrast != .increased {
                if choice == .starlight {
                    StarlightBackdrop()
                } else {
                let strength = choice == .bold ? 0.20 : 0.11
                GeometryReader { room in
                    let size = max(room.size.width, room.size.height)
                    ZStack {
                        tint(strength, at: UnitPoint(x: 0.85, y: 0.08), radius: size * 0.55)
                        tint(strength * 0.8, at: UnitPoint(x: 0.2, y: 1), radius: size * 0.6)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                }
            }
        }
    }

    private func tint(_ strength: Double, at point: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [Color.brand.opacity(strength), Color.brand.opacity(0)],
                       center: point, startRadius: 0, endRadius: radius)
    }
}

/// Tinted glows and drifting dots joined by faint lines. It stands still with Reduce Motion and in a
/// window that is not the one in use.
private struct StarlightBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var window
    @State private var appeared = Date()

    var body: some View {
        ZStack {
            GeometryReader { room in
                let size = max(room.size.width, room.size.height)
                ZStack {
                    glow(0.12, at: UnitPoint(x: 0.9, y: 0), radius: size * 0.5)
                    glow(0.1, at: UnitPoint(x: 0.3, y: 1), radius: size * 0.55)
                    glow(0.07, at: UnitPoint(x: 0.75, y: 0.95), radius: size * 0.45)
                }
            }
            TimelineView(.animation(minimumInterval: 1 / 20, paused: still || window == .inactive)) { time in
                sky(still ? 0 : time.date.timeIntervalSince(appeared))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glow(_ strength: Double, at point: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [Color.brand.opacity(strength), Color.brand.opacity(0)],
                       center: point, startRadius: 0, endRadius: radius)
    }

    private func sky(_ seconds: Double) -> some View {
        Canvas { context, size in
            let dots = Starfield.dots(width: size.width, height: size.height, at: seconds)
            for link in Starfield.links(dots) {
                var line = Path()
                line.move(to: CGPoint(x: dots[link.from].x, y: dots[link.from].y))
                line.addLine(to: CGPoint(x: dots[link.to].x, y: dots[link.to].y))
                context.stroke(line, with: .color(Color.brand.opacity(link.strength * 0.12)), lineWidth: 1)
            }
            for dot in dots {
                let circle = Path(ellipseIn: CGRect(x: dot.x - dot.radius, y: dot.y - dot.radius,
                                                    width: dot.radius * 2, height: dot.radius * 2))
                context.fill(circle, with: .color(Color.brand.opacity(0.35)))
            }
        }
    }
}

/// The sidebar's surface, as the web's "Sidebar style"; the Mac's own material is the start.
struct SidebarSurface: ViewModifier {
    enum Choice: String, CaseIterable { case material, contrast, flat }
    static let key = "sidebarStyle"

    @AppStorage(SidebarSurface.key, store: AppDefaults.current) private var choice = Choice.material.rawValue

    func body(content: Content) -> some View {
        switch Choice(rawValue: choice) ?? .material {
        case .material: content
        case .contrast: content.background(Color.sidebarContrast.ignoresSafeArea())
        case .flat: content.background(Color.page.ignoresSafeArea())
        }
    }
}
