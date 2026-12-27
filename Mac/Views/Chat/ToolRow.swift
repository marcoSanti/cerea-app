import CereaCore
import SwiftUI

private struct ToolMessageKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// The reply a tool's row belongs to, for reading what the server cut.
    var toolMessage: String? {
        get { self[ToolMessageKey.self] }
        set { self[ToolMessageKey.self] = newValue }
    }
}

struct ToolRow: View {
    let tool: ToolCallState

    var body: some View {
        if tool.step?.words == .loadTools {
            // Not work the user asked for: one quiet line.
            Label {
                Text(ToolText.label(tool)).textFont(12)
            } icon: {
                Image(systemName: tool.state == .failed ? "exclamationmark.triangle" : "powerplug").textFont(11)
            }
            .foregroundStyle(Color.inkFaint)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                row
                if let progress = tool.progress, tool.state == .running { ProgressLines(progress: progress) }
                if !tool.nested.isEmpty { NestedCalls(calls: tool.nested).padding(.leading, 20) }
            }
        }
    }

    private var opens: Bool { tool.arguments != nil || tool.result != nil }

    private var row: some View {
        FoldRow(startsOpen: tool.startsOpen, opens: opens) {
            RunIcon(state: tool.state).textFont(11).frame(width: 14)
            if tool.writingBytes != nil {
                Text(L("Writing \(tool.name)… \(max(1, (tool.writingBytes ?? 0) / 1024)) KB")).textFont(12).lineLimit(1)
            } else if tool.step != nil {
                Text(verbatim: ToolText.label(tool)).textFont(12).lineLimit(1).truncationMode(.tail)
                    .help(tool.step?.title ?? ToolText.label(tool))
            } else {
                Text(ToolText.verb(tool.state)).textFont(12).fixedSize()
                Text(verbatim: tool.name).textFont(11, design: .monospaced)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.hoverFill, in: RoundedRectangle(cornerRadius: 4))
                    .lineLimit(1)
                if let summary = tool.summary {
                    Text(verbatim: summary).textFont(12).foregroundStyle(Color.inkFaint).lineLimit(1).truncationMode(.tail)
                }
            }
            if let progress = tool.progress, tool.state == .running {
                Text(verbatim: "(\(ToolText.count(progress)))").textFont(11).monospacedDigit().foregroundStyle(Color.inkFaint).fixedSize()
            }
        } content: {
            ToolDetails(tool: tool)
        }
    }
}

private struct ProgressLines: View {
    let progress: LiveProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let total = progress.total, total > 0 {
                ProgressView(value: min(max(progress.done, 0), total), total: total)
                    .frame(maxWidth: 240)
                    .accessibilityLabel(L("Progress"))
            }
            ForEach(Array(progress.lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1).truncationMode(.tail)
            }
        }
        .padding(.leading, 20)
    }
}

/// The calls a code run made. The ones that went well fold into a line; one that failed or has not
/// ended is what the user has to look at, and stays shown.
private struct NestedCalls: View {
    let calls: [ToolCallState]

    var body: some View {
        let done = calls.filter { $0.state == .done }
        VStack(alignment: .leading, spacing: 4) {
            if !done.isEmpty {
                FoldRow {
                    Text(done.count == 1 ? L("1 tool call made by this code") : L("\(done.count) tool calls made by this code"))
                        .textFont(12)
                } content: {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(done) { AnyView(ToolRow(tool: $0).foldPlace($0.id)) }
                    }
                }
                .foldPlace("nested")
            }
            ForEach(calls.filter { $0.state != .done }) { AnyView(ToolRow(tool: $0).foldPlace($0.id)) }
        }
        // A run's own calls are not searched.
        .environment(\.findPlace, "")
    }
}

/// What a call was given and what came back: readable where the app knows the shape.
private struct ToolDetails: View {
    let tool: ToolCallState
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.toolMessage) private var message
    @State private var whole: ToolWhole?
    @State private var loading = false
    @State private var failed = false
    private var raw = Fold("raw")

    init(tool: ToolCallState) { self.tool = tool }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let arguments = whole?.arguments ?? tool.arguments {
                MonoBox(title: tool.step?.words == .runCode ? L("Code") : L("Input"), text: arguments).foldPlace("arguments")
                    .findPlace("arguments")
            }
            if !tool.hits.isEmpty {
                SearchHits(hits: tool.hits)
                asItCame
            } else if !tool.passages.isEmpty {
                Passages(passages: tool.passages)
                asItCame
            } else if let result = whole?.result ?? tool.result {
                MonoBox(title: tool.state == .failed ? L("Error") : L("Output"), text: result).foldPlace("result")
                    .findPlace("result")
            }
            if tool.truncated, whole == nil, let message, store != nil {
                HStack(spacing: 8) {
                    Button(L("Show the Whole Text")) { read(message) }.buttonStyle(.link).textFont(11).disabled(loading)
                    if loading { ProgressView().controlSize(.mini) }
                    if failed { Text(L("Couldn't read it.")).textFont(11).foregroundStyle(Color.danger) }
                }
            }
        }
    }

    @ViewBuilder private var asItCame: some View {
        Button(raw.isOpen() ? L("Hide the Raw Result") : L("Show the Raw Result")) { raw.set(!raw.isOpen()) }
            .buttonStyle(.link).textFont(11)
        if raw.isOpen(), let result = whole?.result ?? tool.result {
            MonoBox(title: L("Output"), text: result).foldPlace("result")
        }
    }

    private func read(_ message: String) {
        guard let store else { return }
        loading = true
        failed = false
        Task { @MainActor in
            let found = await store.chatActions.wholeTool(message, tool.id)
            loading = false
            whole = found
            failed = found == nil
        }
    }
}

private struct SearchHits: View {
    let hits: [SearchHit]
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                VStack(alignment: .leading, spacing: 1) {
                    Button { openURL(hit.url) } label: {
                        Text(verbatim: hit.title).textFont(12, .medium).foregroundStyle(Color.brand)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .help(hit.url.absoluteString)
                    .accessibilityAddTraits(.isLink)
                    Text(verbatim: hit.url.host() ?? hit.url.absoluteString).textFont(10).foregroundStyle(Color.inkFaint)
                    if !hit.snippet.isEmpty {
                        Text(verbatim: hit.snippet).textFont(11).foregroundStyle(Color.inkMuted)
                            .lineLimit(3).selectableWhenPointed()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct Passages: View {
    let passages: [KnowledgePassage]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(passages.enumerated()), id: \.offset) { index, passage in
                FoldRow {
                    Image(systemName: "text.quote").textFont(11)
                    Text(verbatim: passage.document).textFont(12, .medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: passage.base).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                } content: {
                    Text(verbatim: passage.text).textFont(12).foregroundStyle(Color.inkMuted)
                        .selectableWhenPointed()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Capsule().fill(Color.line).frame(width: 2) }
                }
                .foldPlace("passage\(index)")
            }
        }
    }
}
