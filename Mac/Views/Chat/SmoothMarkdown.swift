import CereaCore
import SwiftUI

/// A reply's text while it is written: word by word at the pace it arrives (web: "Smooth"), unless the
/// setting says as it comes or the Mac asks for less motion. A written reply is shown as it is.
struct SmoothMarkdown: View {
    static let asTheyComeKey = "repliesAsTheyCome"

    let text: String
    let streaming: Bool
    @AppStorage(SmoothMarkdown.asTheyComeKey, store: AppDefaults.current) private var asTheyCome = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pacer: ReplyPacer? = nil
    /// Nil: all of it.
    @State private var written: String? = nil

    private var paced: Bool { streaming && !asTheyCome && !reduceMotion }

    var body: some View {
        MarkdownText(text: paced ? written ?? text : text, streaming: streaming)
            .task(id: paced ? text : nil) { await write() }
    }

    private func write() async {
        guard paced else {
            pacer = nil
            written = nil
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        // What is there when it appears is shown at once.
        var next = pacer ?? ReplyPacer(shown: text)
        next.take(text, at: start)
        repeat {
            written = next.step(text, at: ProcessInfo.processInfo.systemUptime)
            pacer = next
            if next.done { return }
            // A long text takes longer to lay out: fewer steps for it.
            try? await Task.sleep(for: .milliseconds(33 + min(text.utf8.count / 1000, 200)))
        } while !Task.isCancelled
    }
}
