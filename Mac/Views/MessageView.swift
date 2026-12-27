import CereaCore
import SwiftUI

struct MessageView: View {
    let message: MessageState
    let isLast: Bool
    @Bindable var store: MacStore
    @State private var over = false
    /// A long message of the user's is shown whole.
    @State private var unfolded = false
    /// A footer button has the keyboard.
    @FocusState private var focus: String?
    @FocusState private var editorFocused: Bool
    /// Set in an agent session: its messages are a list, and only one that was not sent is tried again.
    @Environment(\.agentContext) private var agent

    private var text: String { message.text }
    /// The occurrence found is in this message's words: they are shown whole.
    private var holdsFound: Bool { store.find.state.hit?.place == message.id + "/text" }
    private var long: Bool { text.utf8.count > 1200 || text.filter(\.isNewline).count > 12 }
    private var actions: MacActions { store.actions }
    private var editing: Bool { agent == nil && store.editing == message.id }
    /// What keeps a user's bubble off the near edge.
    private var indent: CGFloat { agent?.place == .beside ? 32 : 96 }
    @Environment(\.showArtifact) private var show

    var body: some View {
        #if DEBUG
        let _ = OpeningClock.shared.count(.messageBody)
        #endif
        Group {
            if message.role == .user { user } else { assistant }
        }
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message.role == .user ? L("You") : L("Assistant"))
        // The footer's buttons, also while they are hidden.
        .accessibilityActions { menu }
    }

    // MARK: User

    private var blocks: [(key: String, block: BlockState)] { BlockState.keyed(message.blocks) }

    // One rhythm: the footer's row is all that lies between one message and the next.
    private var user: some View {
        VStack(alignment: .trailing, spacing: 0) {
            content
            footer(alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var content: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(blocks, id: \.key) { item in
                switch item.block {
                case .images(let images): ImagesView(images: images, actions: actions).frame(maxWidth: 420, alignment: .trailing)
                case .files(let files): FilesView(files: files, alignment: .trailing, actions: actions)
                case .edited(let artifact): EditedCard(artifact: artifact) { show(artifact) }
                default: EmptyView()
                }
            }
            if editing {
                editor
            } else if !text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    FindableText(text: AttributedString(text)).textFont(14).lineSpacing(4)
                        .environment(\.findPlace, message.id + "/text")
                        .selectableWhenPointed()
                        .lineLimit(long && !unfolded && !holdsFound ? 12 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                    if long {
                        Button(unfolded ? L("Show Less") : L("Show More")) { unfolded.toggle() }
                            .buttonStyle(.link).textFont(12)
                    }
                }
                    .selectablePart()
                    .directedBubble(text)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.bubble, in: RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous))
                    .padding(.leading, indent)
            }
            // "Not sent", under the words it is about.
            ForEach(blocks, id: \.key) { item in
                if case .failure(let failure) = item.block {
                    FailureView(failure: failure, blocked: message.retryBlocked) { retry() }
                        .selectablePart()
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField(L("Message"), text: $store.editText, axis: .vertical)
                .textFieldStyle(.plain).textFont(14).lineLimit(1...12)
                .padding(12)
                .card(stroke: .brandSolid)
                .focused($editorFocused)
                .onExitCommand { store.editing = nil }
                .onAppear { DispatchQueue.main.async { editorFocused = true } }
            HStack {
                Text(L("⌘Return sends")).textFont(11).foregroundStyle(Color.inkFaint)
                Spacer()
                Button(L("Cancel")) { store.editing = nil }.buttonStyle(AppButtonStyle())
                Button(L("Send")) { if actions.edit(message.id, store.editText) { store.editing = nil } }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(store.editText.allSatisfy(\.isWhitespace) || !store.canRevise)
            }
        }
        .padding(.leading, 96)
    }

    // MARK: Assistant

    private var assistant: some View {
        VStack(alignment: .leading, spacing: 0) {
            reply
            if !message.streaming { footer(alignment: .leading) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(FoldedBlocks.of(blocks, streaming: message.streaming)) { item in
                switch item.kind {
                case .summary(let tools):
                    RunSummary(tools: tools, place: message.id + "/" + item.id)
                case .block(let block, let fold):
                    FoldedBlock(place: fold.map { message.id + "/" + $0 }) {
                        BlockView(block: block, messageID: message.id, streaming: message.streaming,
                                  retryBlocked: message.retryBlocked, store: store)
                            .foldPlace(message.id + "/" + item.id)
                            .environment(\.findPlace, message.id + "/" + item.id)
                    }
                }
            }
            if message.streaming, WorkingRidge.trails(message.blocks.map(\.ridgePart)) {
                WorkingRidgeView(frozen: store.sampleRidge, still: store.sampleStill)
            }
            if message.streaming, !held { SilenceNotice(blocks: message.blocks) }
        }
    }

    /// The reply waits for the user or for a time: silence is expected.
    private var held: Bool {
        message.blocks.contains { block in
            if case .waiting = block { return true }
            return block.openAsk != nil
        }
    }

    // MARK: Actions

    private var visible: Bool { over || focus != nil || store.hovered == message.id || (isLast && message.role == .assistant) }

    private func footer(alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 2) {
            if alignment == .trailing {
                if message.dictated {
                    Image(systemName: "mic").textFont(10).foregroundStyle(Color.inkFaint)
                        .help(L("Dictated")).accessibilityLabel(L("Dictated"))
                }
                if let origin = message.origin {
                    Label(origin == "schedule" ? L("Scheduled") : origin == "wake" ? L("Sent after a wait") : L("Sent automatically"),
                          systemImage: "clock.arrow.circlepath")
                        .textFont(10).foregroundStyle(Color.inkFaint)
                }
                time
            }
            if let branch = message.branch { branchControl(branch) }
            Group {
                if !text.isEmpty { CopyButton(text: text, label: L("Copy message")).focused($focus, equals: "copy") }
                if agent != nil {
                    EmptyView()
                } else if message.role == .user {
                    IconButton(symbol: "pencil", label: L("Edit message"), size: 11) { store.startEdit(message) }
                        .focused($focus, equals: "edit")
                        .disabled(!store.canRevise)
                } else if !message.blocks.contains(where: { $0.openAsk != nil }) {
                    IconButton(symbol: "arrow.clockwise", label: L("Try again"), size: 11) { actions.retry(message.id) }
                        .focused($focus, equals: "retry")
                        .disabled(!store.canRevise)
                    if let other = store.chatActions.retryModel, store.composer.models.count > 1 {
                        Menu { modelChoices(other) } label: {
                            Image(systemName: "chevron.down").textFont(8, .semibold).foregroundStyle(Color.inkFaint)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help(L("Try again with another model"))
                        .accessibilityLabel(L("Try again with another model"))
                        .disabled(!store.canRevise)
                    }
                }
                if message.role == .assistant, agent == nil, message.stats != nil {
                    TurnDetailsButton(message: message, store: store)
                }
            }
            // Kept in place when hidden, so nothing moves under the pointer.
            .opacity(visible ? 1 : 0)
            if alignment == .leading { time }
            if let route = message.route, visible {
                Text(verbatim: routeLine(route)).textFont(11).foregroundStyle(Color.inkFaint)
                    .lineLimit(1).truncationMode(.middle).padding(.horizontal, 4)
            }
        }
        .frame(minHeight: 24)
        .padding(.leading, alignment == .leading ? -6 : 0)
    }

    private func routeLine(_ route: Route) -> String {
        let model = route.model.split(separator: "/").last.map(String.init) ?? route.model
        let chosen = route.route.isEmpty ? model : L("\(route.route) with \(model)")
        guard let provider = route.provider, !provider.isEmpty else { return chosen }
        return L("\(chosen) via \(provider)")
    }

    private func modelChoices(_ pick: @escaping @MainActor (String, String) -> Void) -> some View {
        ForEach(store.composer.models) { model in
            Button(model.name) { pick(message.id, model.id) }
        }
    }

    private var time: some View {
        Group {
            if let date = message.time {
                Text(verbatim: [date.formatted(date: .omitted, time: .shortened), message.role == .assistant ? message.model : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .textFont(11).foregroundStyle(Color.inkFaint).padding(.horizontal, 6).lineLimit(1)
                    .opacity(visible ? 1 : 0)
            }
        }
    }

    private func branchControl(_ branch: BranchState) -> some View {
        HStack(spacing: 0) {
            IconButton(symbol: "chevron.left", label: L("Previous version"), size: 10) { actions.showBranch(message.id, -1) }
                .disabled(branch.index <= 1)
            Text(L("\(branch.index) of \(branch.count)")).textFont(11).monospacedDigit().foregroundStyle(Color.inkMuted)
                .fixedSize()
            IconButton(symbol: "chevron.right", label: L("Next version"), size: 10) { actions.showBranch(message.id, 1) }
                .disabled(branch.index >= branch.count)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
    }

    private func retry() {
        if let agent { store.agentsDo { $0.retry(message.id, of: agent.ref) } } else { actions.retry(message.id) }
    }

    @ViewBuilder private var menu: some View {
        if !text.isEmpty {
            Button(L("Copy Message")) { copyToPasteboard(text) }
            if message.role == .assistant { Button(L("Copy as Rich Text")) { copyAsRichText(text) } }
        }
        if let agent {
            if message.role == .user { SessionMessageMenu(store: store, place: agent.place, message: message) }
        } else if message.role == .user {
            Button(L("Edit Message")) { store.startEdit(message) }.disabled(!store.canRevise)
        } else {
            Button(L("Try Again")) { actions.retry(message.id) }.disabled(!store.canRevise)
            if let other = store.chatActions.retryModel, !store.composer.models.isEmpty {
                Menu(L("Try Again With")) { modelChoices(other) }.disabled(!store.canRevise)
            }
        }
    }
}

private extension BlockState {
    var ridgePart: WorkingRidge.Part {
        func run(_ state: RunState) -> LiveRun {
            switch state {
            case .running: .running
            case .waiting: .waiting
            case .done: .done
            case .failed: .failed
            }
        }
        return switch self {
        case .reasoning(let thought): .reasoning(running: thought.running)
        case .tool(let tool): .tool(run(tool.state))
        case .subAgent(let agent): .work(run(agent.state))
        case .task(let task): .work(run(task.state))
        case .approval(let ask): .ask(open: !ask.status.isAnswered)
        case .question(let ask): .ask(open: !ask.status.isAnswered)
        case .compaction, .waiting, .note: .aside
        default: .other
        }
    }
}

private extension View {
    /// A bubble keeps its own width; only the reading direction follows the text.
    func directedBubble(_ text: String) -> some View { modifier(BubbleDirection(text: text)) }
}

private struct BubbleDirection: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        content.environment(\.layoutDirection, CereaCoreDirection.of(text))
    }
}
