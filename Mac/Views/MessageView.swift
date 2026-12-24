import SwiftUI

struct MessageView: View {
    let message: MessageState
    let isLast: Bool
    @Bindable var store: MacStore
    @State private var over = false
    /// A footer button has the keyboard.
    @FocusState private var focus: String?
    @FocusState private var editorFocused: Bool

    private var text: String { message.text }
    private var actions: MacActions { store.actions }
    private var editing: Bool { store.editing == message.id }

    var body: some View {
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
                default: EmptyView()
                }
            }
            if editing {
                editor
            } else if !text.isEmpty {
                Text(verbatim: text).textFont(14).lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .directedBubble(text)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.bubble, in: RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous))
                    .padding(.leading, 96)
            }
            // "Not sent", under the words it is about.
            ForEach(blocks, id: \.key) { item in
                if case .failure(let failure) = item.block {
                    FailureView(failure: failure, blocked: message.retryBlocked) { actions.retry(message.id) }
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
            ForEach(blocks, id: \.key) { item in
                BlockView(block: item.block, messageID: message.id, streaming: message.streaming,
                          retryBlocked: message.retryBlocked, store: store)
                    .foldPlace(message.id + "/" + item.key)
            }
            if message.streaming, waitingForText {
                HStack(spacing: 6) {
                    LiveDot(color: .inkFaint)
                    Text(L("Writing…")).textFont(12).foregroundStyle(Color.inkFaint)
                }
            }
        }
    }

    /// Nothing on screen says that more is coming.
    private var waitingForText: Bool {
        switch message.blocks.last {
        case .markdown, .reasoning: false
        case .tool(let tool): tool.state == .done || tool.state == .failed
        case .subAgent(let agent): agent.state == .done || agent.state == .failed
        case .approval(let ask): ask.status != .open && ask.status != .sending
        case .question(let ask): ask.status != .open && ask.status != .sending
        default: true
        }
    }

    // MARK: Actions

    private var visible: Bool { over || focus != nil || store.hovered == message.id || (isLast && message.role == .assistant) }

    private func footer(alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 2) {
            if alignment == .trailing { time }
            if let branch = message.branch { branchControl(branch) }
            Group {
                if !text.isEmpty { CopyButton(text: text, label: L("Copy message")).focused($focus, equals: "copy") }
                if message.role == .user {
                    IconButton(symbol: "pencil", label: L("Edit message"), size: 11) { store.startEdit(message) }
                        .focused($focus, equals: "edit")
                        .disabled(!store.canRevise)
                } else if !message.blocks.contains(where: { $0.openAsk != nil }) {
                    IconButton(symbol: "arrow.clockwise", label: L("Try again"), size: 11) { actions.retry(message.id) }
                        .focused($focus, equals: "retry")
                        .disabled(!store.canRevise)
                }
            }
            // Kept in place when hidden, so nothing moves under the pointer.
            .opacity(visible ? 1 : 0)
            if alignment == .leading { time }
        }
        .frame(minHeight: 24)
        .padding(.leading, alignment == .leading ? -6 : 0)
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

    @ViewBuilder private var menu: some View {
        if !text.isEmpty { Button(L("Copy Message")) { copyToPasteboard(text) } }
        if message.role == .user {
            Button(L("Edit Message")) { store.startEdit(message) }.disabled(!store.canRevise)
        } else {
            Button(L("Try Again")) { actions.retry(message.id) }.disabled(!store.canRevise)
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
