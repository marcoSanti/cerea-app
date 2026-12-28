import CereaCore
import SwiftUI

/// The session's actions in its toolbar menu.
struct SessionActionsMenu: View {
    let store: MacStore
    let session: SessionState

    var body: some View {
        let ref = session.ref
        if session.abilities.compact {
            Button(L("Compact Now")) { store.agentsDo { $0.compact(ref) } }.disabled(session.busy)
        }
        if session.abilities.undo {
            Button(L("Try Last Turn Again…")) {
                if let last = session.lastSent {
                    store.code.sheet = .tryAgain(ref, message: last.id, text: last.text, files: session.hasFiles(last.id))
                }
            }
            .disabled(session.busy || session.lastSent == nil)
            Button(L("Undo Last Turn…")) {
                if let last = session.lastSent { store.code.sheet = .undo(ref, message: last.id, text: last.text) }
            }
            .disabled(session.busy || session.lastSent == nil)
        }
        if session.undone && session.abilities.redo {
            Button(L("Take Back the Undo")) { store.agentsDo { $0.undo(nil, of: ref) } }.disabled(session.busy)
        }
        Button(L("Fork From Here…")) { store.code.sheet = .fork(ref, upto: nil) }
        Button(L("Permissions Given…")) { store.code.sheet = .permissions(ref) }
        Button(L("Connectors…")) { store.code.sheet = .connectors(ref) }
    }
}

/// On a message of the user's in a session.
struct SessionMessageMenu: View {
    let store: MacStore
    let place: AgentPlace
    let message: MessageState

    var body: some View {
        if let session = store.session(in: place), !session.readOnly,
           !message.blocks.contains(where: { if case .failure = $0 { true } else { false } }) {
            let ref = session.ref
            let text = message.blocks.compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
            Divider()
            if place == .window {
                Button(L("Changes of This Turn")) { store.showTurnChanges(message.id) }
            }
            if session.abilities.undo {
                if !text.isEmpty {
                    Button(L("Try Again From Here…")) {
                        store.code.sheet = .tryAgain(ref, message: message.id, text: text,
                                                     files: session.hasFiles(message.id))
                    }
                    .disabled(session.busy)
                }
                Button(L("Undo From Here…")) { store.code.sheet = .undo(ref, message: message.id, text: text) }
                    .disabled(session.busy)
            }
            Button(L("Fork From Here…")) { store.code.sheet = .fork(ref, upto: message.id) }
        }
    }
}

extension SessionState {
    /// Whether the user's message had files with it.
    /// Earlier messages were summarised at some point of what is loaded.
    var compacted: Bool {
        transcript.messages.contains { $0.blocks.contains { if case .compaction = $0 { true } else { false } } }
    }

    func hasFiles(_ message: String) -> Bool {
        transcript.messages.first { $0.id == message }?.blocks.contains { if case .files = $0 { true } else { false } } ?? false
    }
}

extension MacStore {
    func showTurnChanges(_ message: String) {
        panel = nil
        agentsDo { $0.showChanges(.turn(message)) }
    }
}

/// How approvals and limits stand, above the transcript.
struct SessionNotices: View {
    let store: MacStore
    let session: SessionState

    var body: some View {
        if session.undone {
            line("arrow.uturn.backward", L("The last turn was undone. Sending a message keeps it that way.")) {
                if session.abilities.redo {
                    Button(L("Take Back")) { store.agentsDo { $0.undo(nil, of: session.ref) } }
                        .buttonStyle(AppButtonStyle()).fixedSize()
                }
            }
        }
        if session.staleDeny || session.stalePolicy {
            line("lock.trianglebadge.exclamationmark",
                 L("Limits set before still hold in this session. A new session or a fork starts without them.")) {
                Button(L("Fork…")) { store.code.sheet = .fork(session.ref, upto: nil) }
                    .buttonStyle(AppButtonStyle()).fixedSize()
            }
        }
        if let starter = session.startedBy {
            line("arrow.turn.down.right", L("Another session started this one.")) {
                Button(starter.title.isEmpty ? L("Open It") : starter.title) { store.openSession(starter.ref) }
                    .buttonStyle(.link).lineLimit(1)
            }
        } else if let chat = session.chatID {
            line("bubble.left", L("A chat started this session.")) {
                Button(L("Open the Chat")) { store.select(chat) }.buttonStyle(.link)
            }
        }
    }

    private func line<Action: View>(_ symbol: String, _ text: String, @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                action().textFont(12)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
        }
        .background(Color.sunken)
    }
}

/// The mode of a running session.
struct ModeMenu: View {
    let store: MacStore
    let session: SessionState
    /// Those worth offering (`AgentModes`); the one it is in may not be among them.
    let modes: [AgentChoice]
    let compact: Bool

    var body: some View {
        let current = session.modes.first { $0.id == session.modeID }
        Menu {
            ForEach(modes) { mode in
                Toggle(isOn: Binding(get: { mode.id == session.modeID },
                                     set: { if $0 { store.agentsDo { $0.setMode(mode.id, of: session.ref) } } })) {
                    Text(verbatim: mode.name)
                    if !mode.detail.isEmpty { Text(verbatim: mode.detail) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "switch.2").textFont(12)
                if !compact { Text(verbatim: current?.name ?? L("Mode")).textFont(12, .medium).lineLimit(1) }
            }
        }
        .menuStyle(.button).buttonStyle(.borderless).fixedSize()
        .help(L("Mode: \(current?.name ?? "")"))
        .accessibilityLabel(L("Mode: \(current?.name ?? "")"))
    }
}

/// The commands that fit what is typed after "/".
struct SlashSuggestions: View {
    let store: MacStore
    let session: SessionState
    @Binding var draft: String

    private var typed: String? {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return nil }
        return String(draft.dropFirst())
    }

    private var found: [AgentSlash] {
        guard let typed else { return [] }
        var own = [AgentSlash(name: "new", detail: L("A new session in this folder"))]
        if session.abilities.compact { own.append(AgentSlash(name: "compact", detail: L("Summarise to free context"))) }
        if session.abilities.undo { own.append(AgentSlash(name: "undo", detail: L("Undo the last turn"))) }
        let theirs = (session.commands ?? []).filter { command in !own.contains { $0.name == command.name } }
        return (own + theirs).filter { $0.name.localizedCaseInsensitiveContains(typed) || typed.isEmpty }
    }

    var body: some View {
        let shown = found
        Group {
            if !shown.isEmpty, !(shown.count == 1 && shown[0].name == typed) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(shown) { command in
                            Button { draft = "/" + command.name + " " } label: {
                                HStack(spacing: 8) {
                                    Text(verbatim: "/" + PlainText.visible(command.name)).textFont(12, .medium)
                                    Text(verbatim: PlainText.visible(command.detail)).textFont(11)
                                        .foregroundStyle(Color.inkMuted).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                            }
                            .buttonStyle(RowButtonStyle(selected: false))
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(shown.count) * 26, 160))
            }
        }
        .onChange(of: typed != nil) { _, writing in
            if writing { store.agentsDo { $0.loadCommands(session.ref) } }
        }
    }
}

/// The context ring; a click says what is in the context, what the session cost and the quotas.
struct ContextButton: View {
    let store: MacStore
    let session: SessionState
    let used: Double
    @State private var open = false

    var body: some View {
        Button { open = true } label: { ContextMeter(used: used) }
            .buttonStyle(QuietButtonStyle())
            .popover(isPresented: $open, arrowEdge: .top) {
                ContextPopover(store: store, session: session) { open = false }
            }
    }
}

private struct ContextPopover: View {
    let store: MacStore
    let session: SessionState
    let close: () -> Void
    @State private var model: SessionUsageModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let used = session.usedTokens, let max = session.maxTokens {
                let had = used.formatted(), of = max.formatted()
                row(L("Context"), L("\(had) of \(of) tokens"))
            }
            if let tokens = session.tokens {
                if let n = tokens.input { row(L("Input"), n.formatted()) }
                if let n = tokens.output { row(L("Output"), n.formatted()) }
                if let n = tokens.cacheRead { row(L("Cache read"), n.formatted()) }
                if let n = tokens.reasoning { row(L("Reasoning"), n.formatted()) }
            }
            if session.compacted {
                Text(L("Earlier messages were compacted.")).textFont(11).foregroundStyle(Color.inkMuted)
            }
            if let model {
                cost(model)
                if !model.quotas.isEmpty { quotas(model.quotas) }
            }
            if session.abilities.compact {
                Button(L("Compact Now")) {
                    store.agentsDo { $0.compact(session.ref) }
                    close()
                }
                .buttonStyle(AppButtonStyle()).disabled(session.busy)
            }
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
        .task {
            guard let context = store.pages else { return }
            let made = SessionUsageModel(context, ref: session.ref)
            model = made
            await made.load()
        }
    }

    @ViewBuilder private func cost(_ model: SessionUsageModel) -> some View {
        switch model.phase {
        case .loading: ProgressView().controlSize(.small)
        case .failed(let problem):
            Text(verbatim: LiveMapping.words(problem)).textFont(11).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        case .ready:
            if model.usage?.available == true, let figures = model.usage?.session {
                // The gateway's own count, apart from the engine's above: the two differ a little.
                let sent = TurnWords.tokens(figures.promptTokens ?? 0)
                let written = TurnWords.tokens(figures.completionTokens ?? 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Cost")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
                    row(L("This session"), TurnWords.cost(figures.cost, currency: model.usage?.currency))
                    Text(L("\(sent) in · \(written) out")).textFont(11).foregroundStyle(Color.inkMuted)
                    Text(L("Cost and tokens of the requests this session sent through the gateway."))
                        .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L("No cost figures for this session.")).textFont(11).foregroundStyle(Color.inkMuted)
            }
        }
    }

    /// The same rows as in Settings, Usage. Scrolls where there are many: the popover has no room to grow.
    private func quotas(_ sections: [UsageReport.Section]) -> some View {
        let count = sections.reduce(0) { $0 + $1.entries.count + ($1.error == nil ? 0 : 1) }
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text(L("Quotas")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
            if count > 5 {
                ScrollView { quotaRows(sections) }.frame(height: 240)
            } else {
                quotaRows(sections)
            }
        }
    }

    private func quotaRows(_ sections: [UsageReport.Section]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                if let error = section.error {
                    Text(verbatim: section.title + ": " + error).textFont(11).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(section.entries.enumerated()), id: \.offset) { _, entry in
                    QuotaRow(entry: entry).textFont(12)
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: name).textFont(12).foregroundStyle(Color.inkMuted)
            Spacer(minLength: 8)
            Text(verbatim: value).textFont(12).monospacedDigit().textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}
