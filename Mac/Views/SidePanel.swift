import SwiftUI

/// A pane with a panel at its trailing side, whose edge can be dragged. Where there is no room for
/// both, the panel covers the pane: it has its own button to close it.
///
/// Not `.inspector`: inside a split view's detail it gives the window a wider least size than it has,
/// also while closed, so that small windows cut their content off at both sides.
struct SidePanel<Pane: View, Panel: View>: View {
    let shown: Bool
    /// The user chose to give the panel all the room.
    var fills = false
    /// For a page or a session's tabs, which need more room than a session beside its chat; each keeps
    /// the width the user gave it.
    var wide = false
    @ViewBuilder let pane: Pane
    @ViewBuilder let panel: Panel
    @AppStorage("sidePanelWidth", store: AppDefaults.current) private var narrowWidth = 420.0
    @AppStorage("sidePanelWideWidth", store: AppDefaults.current) private var wideWidth = 520.0
    @State private var before: Double?
    @State private var pointing = false
    @Environment(\.layoutDirection) private var direction

    private let leastPanel = 300.0, leastPane = 320.0
    private var width: Double { wide ? wideWidth : narrowWidth }

    var body: some View {
        GeometryReader { room in
            let total = room.size.width
            let covers = shown && (fills || total < leastPane + leastPanel)
            let most = max(leastPanel, total - leastPane)
            let side = min(max(width, leastPanel), most)
            pane
                .frame(width: shown && !covers ? total - side : total)
                .frame(width: total, height: room.size.height, alignment: .leading)
                // Neither the pointer nor the keyboard reaches what can't be seen. The message field gives
                // the keyboard up by itself when disabled (`ComposerTextView`).
                .disabled(covers)
                // The title bar lets what is under it show through, above the panel.
                .opacity(covers ? 0 : 1)
                .accessibilityHidden(covers)
                .overlay(alignment: .trailing) {
                    if shown {
                        panel
                            .environment(\.sidePanelAlone, total < leastPane + leastPanel)
                            .frame(width: covers ? total : side, height: room.size.height, alignment: .leading)
                            // What needs more room than there is does not reach over the pane.
                            .clipped()
                            .overlay(alignment: .leading) { if !covers { edge(side, most: most) } }
                    }
                }
        }
    }

    /// The pointer over the edge; put back once, also when the panel goes from under it.
    private func point(_ over: Bool) {
        guard over != pointing else { return }
        pointing = over
        if over { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }

    private func edge(_ side: Double, most: Double) -> some View {
        Rectangle().fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .frame(width: 9)
            .contentShape(Rectangle())
            .onHover { point($0) }
            .onDisappear {
                point(false)
                before = nil
            }
            // Of the window: the edge moves under the pointer.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = before ?? side
                    before = start
                    let wider = direction == .rightToLeft ? drag.translation.width : -drag.translation.width
                    let next = min(max(start + wider, leastPanel), most)
                    if wide { wideWidth = next } else { narrowWidth = next }
                }
                .onEnded { _ in before = nil })
            .offset(x: direction == .rightToLeft ? 4 : -4)
            .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// There is no room for the pane beside the panel.
    @Entry var sidePanelAlone = false
}
