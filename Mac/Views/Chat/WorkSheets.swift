import CereaCore
import SwiftUI

/// What a transcript sheet shows, as plain values.
struct WorkTranscriptState: Equatable {
    var title = ""
    var model: String? = nil
    var state = ""
    var entries: [TranscriptEntry] = []
    var result: String? = nil
    var error: String? = nil
    var blocked: [String] = []
    var truncated = false
    var loading = true
    var failed = false
}

/// A sub-agent's or a background task's transcript, read again while it runs: over the chat, or in the
/// panel where it was opened from the panel's list.
struct WorkTranscriptSheet: View {
    let work: ShownWork
    let context: PageContext?
    var sample: WorkTranscriptState? = nil
    var inPanel = false
    @State private var model: WorkTranscriptModel?
    @Environment(\.dismiss) private var dismiss

    init(work: ShownWork, context: PageContext?, sample: WorkTranscriptState? = nil, inPanel: Bool = false) {
        self.work = work; self.context = context; self.sample = sample; self.inPanel = inPanel
    }

    var body: some View {
        let close: (() -> Void)? = inPanel ? nil : { dismiss() }
        return WorkTranscriptContent(state: state, retry: { Task { await model?.load() } }, close: close)
            .frame(minWidth: inPanel ? nil : 480, idealWidth: inPanel ? nil : 640,
                   minHeight: inPanel ? nil : 420, idealHeight: inPanel ? nil : 620)
            .task(id: work.id) {
                guard let context else { return }
                let made = WorkTranscriptModel(context, conversation: work.chat, subject: work.subject)
                model = made
                await made.load()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if made.running { await made.load() }
                }
            }
    }

    private var state: WorkTranscriptState {
        if let sample { return sample }
        guard let model else { return WorkTranscriptState() }
        var failed = false
        if case .failed = model.phase { failed = true }
        return WorkTranscriptState(title: model.title, model: model.model, state: model.state, entries: model.entries,
                                   result: model.result, error: model.error, blocked: model.blocked,
                                   truncated: model.truncated, loading: model.phase == .loading, failed: failed)
    }
}

struct WorkTranscriptContent: View {
    let state: WorkTranscriptState
    let retry: () -> Void
    /// Nil in the panel, whose header has the title and the ways out.
    let close: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if close != nil {
                    Text(verbatim: state.title).textFont(14, .semibold).lineLimit(1).truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                }
                if let model = state.model {
                    Text(verbatim: model).textFont(11, design: .monospaced).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 8)
                if !state.state.isEmpty { Text(WorkWords.state(state.state)).textFont(12).foregroundStyle(Color.inkMuted) }
                if let close { Button(L("Done"), action: close).keyboardShortcut(.cancelAction) }
            }
            .padding(12)
            Divider()
            if state.loading {
                ProgressView(L("Loading…")).controlSize(.small).textFont(12).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.failed {
                PlaceholderView(symbol: "exclamationmark.triangle", title: L("This transcript couldn't be loaded"),
                                button: L("Try Again"), action: retry)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if !state.blocked.isEmpty {
                            Text(L("It needs your approval to use \(state.blocked.joined(separator: ", ")). Ask the assistant to continue once you have allowed it."))
                                .textFont(12).foregroundStyle(Color.warn)
                        }
                        ForEach(Array(state.entries.enumerated()), id: \.offset) { index, entry in
                            WorkEntry(entry: entry).foldPlace("work/\(index)")
                        }
                        if state.entries.isEmpty { Text(L("Nothing yet.")).textFont(12).foregroundStyle(Color.inkFaint) }
                        if state.truncated { Text(L("Some of it is left out.")).textFont(11).foregroundStyle(Color.inkFaint) }
                        if let result = state.result, !result.isEmpty {
                            Divider()
                            Text(L("Result")).textFont(11, .medium).foregroundStyle(Color.inkFaint)
                            MarkdownText(text: Citations.replaced(in: result), size: 13)
                        }
                        if let error = state.error, !error.isEmpty {
                            Text(L("Why it stopped")).textFont(11, .medium).foregroundStyle(Color.inkFaint)
                            Text(verbatim: error).textFont(12).foregroundStyle(Color.warn).textSelection(.enabled)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct WorkEntry: View {
    let entry: TranscriptEntry

    var body: some View {
        switch entry.kind {
        case "asked": said(L("Asked"), entry.text ?? "", muted: true)
        case "wrote": said(L("Wrote"), entry.text ?? "", muted: false)
        case "call":
            ToolRow(tool: call).foldPlace(entry.id ?? entry.tool ?? "call")
        default:
            Text(verbatim: entry.text ?? "").textFont(11).foregroundStyle(entry.failed == true ? Color.warn : Color.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func said(_ label: String, _ text: String, muted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).textFont(11, .medium).foregroundStyle(Color.inkFaint)
            MarkdownText(text: Citations.replaced(in: text), size: 13, color: muted ? .inkMuted : .ink)
            if entry.dropped == true { Text(L("Some of it is left out.")).textFont(11).foregroundStyle(Color.inkFaint) }
        }
    }

    private var call: ToolCallState {
        let state: RunState = switch entry.outcome {
        case "ok": .done
        case "pending": .running
        default: .failed
        }
        var call = ToolCallState(id: entry.id ?? "", name: entry.tool ?? "", state: state, summary: entry.label,
                                 arguments: entry.args, result: entry.result)
        if entry.builtin == true, let tool = entry.tool {
            let parameters = entry.args.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8)) }
            call.step = ToolSteps.step(name: tool, parameters: parameters ?? [:])
        }
        call.refused = entry.outcome == "refused"
        return call
    }
}

/// The chat's sheets, attached where the chat is shown.
struct ChatSheets: ViewModifier {
    @Bindable var store: MacStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.shownWork) { work in
                WorkTranscriptSheet(work: work, context: store.pages, sample: store.sampleWork).environment(store)
            }
    }
}
