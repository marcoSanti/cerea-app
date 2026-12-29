/// The mountain ridge shown while the model works: the pixel art, its timing and where it stands,
/// as in the web interface (`MessageAvatar.svelte` and `ChatMessage.svelte`).
public enum WorkingRidge {
    public static let columns = 24, rows = 8
    /// The filled pixels, x and y from the top left.
    public static let cells: [(x: Int, y: Int)] = [
        (11, 0), (10, 1), (12, 1), (9, 2), (13, 2), (7, 3), (8, 3), (14, 3), (5, 4), (6, 4), (15, 4), (20, 4),
        (4, 5), (16, 5), (19, 5), (21, 5), (0, 6), (1, 6), (2, 6), (3, 6), (17, 6), (18, 6), (22, 6), (23, 7),
    ]

    /// Seconds of one round.
    public static let period = 2.0

    public struct Frame: Equatable, Sendable {
        /// How many columns from the left are shown.
        public var columns: Int
        public var opacity: Double
        public init(columns: Int, opacity: Double) { self.columns = columns; self.opacity = opacity }
    }

    /// The whole ridge, standing still: what Reduce Motion shows.
    public static let still = Frame(columns: columns, opacity: 1)

    /// `seconds` after the ridge appeared. Half a round draws it column by column, then it stays
    /// (to 65 %), fades (to 80 %) and is gone until the next round. Each stretch goes in 24 steps,
    /// as CSS `steps(24)` does.
    public static func frame(at seconds: Double) -> Frame {
        let at = max(0, seconds).truncatingRemainder(dividingBy: period) / period
        /// The step reached in a stretch; the slack keeps a step's own time on it.
        func step(from: Double, length: Double) -> Int { min(23, Int((at - from) / length * 24 + 1e-9)) }
        if at < 0.5 { return Frame(columns: step(from: 0, length: 0.5), opacity: 1) }
        if at < 0.65 { return still }
        if at < 0.8 { return Frame(columns: columns, opacity: 1 - Double(step(from: 0.65, length: 0.15)) / 24) }
        return Frame(columns: columns, opacity: 0)
    }

    /// Where in a round the frame becomes another one: the drawing's steps, the whole ridge, the
    /// fade's steps and the gap.
    private static let changes: [Double] = {
        var times: [Double] = []
        for step in 0..<24 { times.append(Double(step) / 24.0 * 0.5 * period) }
        times.append(0.5 * period)
        for step in 1..<24 { times.append((0.65 + Double(step) / 24.0 * 0.15) * period) }
        times.append(0.8 * period)
        return times
    }()

    /// The first time after `seconds` when `frame` answers something else: nothing is to be drawn
    /// before it.
    public static func change(after seconds: Double) -> Double {
        let time = max(0, seconds)
        let round = (time / period).rounded(.down) * period
        return round + (changes.first { $0 > time - round + 1e-6 } ?? period)
    }

    /// A part of a reply, as far as the ridge cares.
    public enum Part: Equatable, Sendable {
        case reasoning(running: Bool)
        case tool(LiveRun)
        /// A helper or a background task.
        case work(LiveRun)
        /// An approval or a question, open while it waits for the user.
        case ask(open: Bool)
        /// Text and every other card.
        case other
        /// A note beside the reply, not a part of it.
        case aside
    }

    /// Whether the ridge stands under a reply that is being written: when nothing has arrived, and
    /// after a part that does not show on its own that work goes on. Never while the reply waits
    /// for the user's answer.
    public static func trails(_ parts: [Part]) -> Bool {
        switch parts.last(where: { $0 != .aside }) {
        case nil, .other, .aside: true
        case .reasoning(let running): !running
        case .tool(let run): run == .done || run == .failed
        case .work(let run): run != .running
        case .ask(let open): !open
        }
    }
}
