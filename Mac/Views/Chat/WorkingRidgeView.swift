import CereaCore
import SwiftUI

/// The mountain ridge that says the model is working: Cerea's own mark, drawn column by column,
/// held, faded and drawn again. With Reduce Motion it stands still.
struct WorkingRidgeView: View {
    /// For the pictures: the time the drawing is held at.
    var frozen: Double? = nil
    /// For the pictures: as with Reduce Motion.
    var still = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.textScale) private var scale
    @State private var start = Date()
    /// Not scrolled out of sight: nothing moves when it is.
    @State private var onScreen = false
    @State private var inView = true

    /// Two points to a pixel, 16 high, as on the web interface.
    private var cell: CGFloat { 2 * scale }
    private var moving: Bool { !still && !reduceMotion && frozen == nil }

    var body: some View {
        Group {
            if moving {
                // Drawn when the frame changes, not at every refresh of the screen.
                TimelineView(RidgeSchedule(start: start, paused: !(onScreen && inView))) { context in
                    ridge(WorkingRidge.frame(at: context.date.timeIntervalSince(start)))
                }
            } else {
                ridge(frozen.map { still || reduceMotion ? WorkingRidge.still : WorkingRidge.frame(at: $0) } ?? WorkingRidge.still)
            }
        }
        .frame(width: CGFloat(WorkingRidge.columns) * cell, height: CGFloat(WorkingRidge.rows) * cell)
        .background {
            GeometryReader { proxy in
                let seen = proxy.bounds(of: .scrollView).map { $0.intersects(CGRect(origin: .zero, size: proxy.size)) } ?? true
                Color.clear.onChange(of: seen, initial: true) { _, now in inView = now }
            }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        // The mountains read from the left in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(L("Generating response"))
        .accessibilityAddTraits(.isImage)
    }

    private func ridge(_ frame: WorkingRidge.Frame) -> some View {
        let color: Color = colorScheme == .dark ? .white : .black
        let side = cell
        return Canvas { context, _ in
            context.opacity = frame.opacity
            var path = Path()
            for pixel in WorkingRidge.cells where pixel.x < frame.columns {
                path.addRect(CGRect(x: CGFloat(pixel.x) * side, y: CGFloat(pixel.y) * side, width: side, height: side))
            }
            context.fill(path, with: .color(color), style: FillStyle(antialiased: false))
        }
    }
}

/// The times at which the ridge looks different. Paused: what is there stays.
private struct RidgeSchedule: TimelineSchedule {
    var start: Date
    var paused: Bool

    struct Entries: Sequence, IteratorProtocol {
        let start: Date
        let paused: Bool
        var date: Date?

        mutating func next() -> Date? {
            guard let now = date else { return nil }
            // A millisecond into the new frame, so that rounding never asks for the one before.
            date = paused ? nil
                : start.addingTimeInterval(WorkingRidge.change(after: now.timeIntervalSince(start)) + 0.001)
            return now
        }
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(start: start, paused: paused, date: startDate)
    }
}
