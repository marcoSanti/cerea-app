import CereaCore
import SwiftUI

/// "Earlier messages were summarized", with the summary to read.
struct CompactionNote: View {
    let running: Bool
    var summary: String? = nil
    private var fold = Fold("summary")

    init(running: Bool, summary: String? = nil) {
        self.running = running
        self.summary = summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if running { LiveDot(color: .inkFaint) }
                // The web's words.
                Text(running ? L("Summarizing earlier messages…") : L("Earlier messages were summarized for the assistant"))
                    .textFont(12).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let summary {
                Button(fold.isOpen() ? L("Hide Summary") : L("Show Summary")) { fold.set(!fold.isOpen()) }
                    .buttonStyle(.link).textFont(11)
                if fold.isOpen() {
                    MarkdownText(text: summary, size: 12, color: .inkMuted).padding(.leading, 10)
                        .overlay(alignment: .leading) { Color.line.frame(width: 2) }
                }
            }
        }
    }
}

/// "Waiting, resumes in 4:10", with "Check Now".
struct WaitingBanner: View {
    let until: Date
    var reason: String? = nil
    let messageID: String
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.agentContext) private var agent
    @State private var checking = false
    @State private var failed = false

    init(until: Date, reason: String? = nil, messageID: String) {
        self.until = until
        self.reason = reason
        self.messageID = messageID
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = Int(until.timeIntervalSince(context.date).rounded(.up))
            HStack(spacing: 8) {
                Image(systemName: "clock").textFont(12).accessibilityHidden(true)
                Text(words(left)).textFont(12).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if failed { Text(L("Couldn't check early. Still waiting.")).textFont(12).foregroundStyle(Color.danger) }
                if agent == nil, !checking, left > -15, store?.chatActions.wake != nil {
                    Button(L("Check Now"), action: wake).buttonStyle(.link).textFont(12)
                        .help(L("Check now instead of waiting"))
                }
            }
            .foregroundStyle(Color.inkFaint)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .card(radius: Radius.md, fill: .sunken)
        }
    }

    private func words(_ left: Int) -> String {
        if left < -15 {
            return reason.map { L("Waiting for \($0) — running late, checking…") } ?? L("Waiting — running late, checking…")
        }
        if checking { return reason.map { L("Waiting for \($0) — checking now…") } ?? L("Waiting — checking now…") }
        let seconds = max(0, left)
        let time = "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
        return reason.map { L("Waiting for \($0) — resumes in \(time)") } ?? L("Waiting — resumes in \(time)")
    }

    private func wake() {
        guard let wake = store?.chatActions.wake else { return }
        checking = true
        failed = false
        Task { @MainActor in
            if await !wake(messageID) {
                checking = false
                failed = true
            }
        }
    }
}

/// "Still working — no output for 40 s", while nothing new arrives.
struct SilenceNotice: View {
    let blocks: [BlockState]
    @State private var since = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let quiet = Int(context.date.timeIntervalSince(since))
            // Shown after twenty seconds, in steps of fifteen, as in the web interface.
            if quiet >= 20 {
                let shown = quiet / 15 * 15
                Text(shown < 60 ? L("Still working — no output for \(shown) s") : L("Still working — no output for \(shown / 60) min"))
                    .textFont(11).foregroundStyle(Color.inkFaint)
            }
        }
        .onChange(of: blocks) { since = Date() }
    }
}

/// "Checking with the reviewer…", or the provider being tried again, counted down.
struct LiveNoteLine: View {
    let note: LiveNote

    var body: some View {
        switch note {
        case .reviewing:
            line(L("Checking with the reviewer…"), symbol: "checkmark.shield")
        case .retrying(let attempt, let reason, let next):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let why = reason.isEmpty ? L("The model's provider didn't answer") : PlainText.visible(reason)
                let left = next.map { Int($0.timeIntervalSince(context.date).rounded(.up)) }
                if let left, left > 0 {
                    line(L("Retrying: \(why) (attempt \(String(attempt)), next try in \(String(left)) s)"), symbol: "arrow.clockwise")
                } else {
                    line(L("Retrying: \(why) (attempt \(String(attempt)), trying again now)"), symbol: "arrow.clockwise")
                }
            }
        }
    }

    private func line(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).textFont(12).foregroundStyle(Color.inkFaint)
            .fixedSize(horizontal: false, vertical: true)
    }
}
