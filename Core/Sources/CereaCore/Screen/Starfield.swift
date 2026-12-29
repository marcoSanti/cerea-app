import Foundation

/// The dots of the "Starlight" background: where each is at a time, and which are near enough to be
/// joined by a line. As the web interface's, without its pointer effects.
public struct Starfield: Equatable, Sendable {
    public struct Dot: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var radius: Double
    }
    public struct Link: Equatable, Sendable {
        public var from: Int
        public var to: Int
        /// 1 where they touch, 0 at the reach of a line.
        public var strength: Double
    }
    public static let reach = 110.0
    /// The dots live in a field of this size, whatever the pane's: resizing only shows more or less
    /// of it, and no dot moves. Larger than any screen.
    static let field = (width: 3840.0, height: 2400.0)
    static let count = 300
    /// Drawn this far past each edge, so a dot does not appear or vanish in sight.
    static let margin = 20.0

    /// The dots in a pane, `seconds` after it came into view. The same at the same time every time:
    /// nothing is kept between drawings. Each drifts a few points a second and comes back on the
    /// other side of the field.
    public static func dots(width: Double, height: Double, at seconds: Double) -> [Dot] {
        guard width > 0, height > 0 else { return [] }
        var random = Seeded(state: 0x9E37_79B9_7F4A_7C15)
        let wide = field.width, high = field.height
        return (0..<count).compactMap { _ in
            let x = random.next() * wide, y = random.next() * high
            let vx = (random.next() - 0.5) * 10, vy = (random.next() - 0.5) * 10
            let dot = Dot(x: wrap(x + vx * seconds, wide) - margin, y: wrap(y + vy * seconds, high) - margin,
                          radius: 1 + random.next() * 1.6)
            return dot.x <= width + margin && dot.y <= height + margin ? dot : nil
        }
    }

    public static func links(_ dots: [Dot]) -> [Link] {
        var out: [Link] = []
        for i in dots.indices {
            for j in dots.indices where j > i {
                let dx = dots[i].x - dots[j].x, dy = dots[i].y - dots[j].y
                let far = (dx * dx + dy * dy).squareRoot()
                if far <= reach { out.append(Link(from: i, to: j, strength: 1 - far / reach)) }
            }
        }
        return out
    }

    private static func wrap(_ value: Double, _ size: Double) -> Double {
        let rest = value.truncatingRemainder(dividingBy: size)
        return rest < 0 ? rest + size : rest
    }

    /// A small generator with a fixed start, so the sky is the same at every launch.
    private struct Seeded {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
