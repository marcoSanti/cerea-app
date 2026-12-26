import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// An agent session: in the window, or, narrow, beside a chat.
struct AgentSessionView: View {
    @Bindable var store: MacStore
    let place: AgentPlace
    @State private var dropping = false

    private var session: SessionState? { store.session(in: place) }
    private var gutter: CGFloat { place == .beside ? 14 : Metrics.gutter }

    var body: some View {
        if let session {
            Group {
                if place == .window { window(session) } else { content(session) }
            }
            // Closed by its own buttons only, so that no other way of going cancels or runs.
            .sheet(isPresented: Binding(get: { session.commandToConfirm != nil }, set: { _ in })) {
                if let command = store.session(in: place)?.commandToConfirm {
                    CommandConfirmSheet(command: command, run: { store.runCommand(command, of: session.ref) },
                                        cancel: { store.cancelCommand(command, of: session.ref) })
                        .environment(store)
                }
            }
        }
    }

    private func window(_ session: SessionState) -> some View {
        content(session)
            .navigationTitle(session.title)
            .navigationSubtitle([session.folder, session.computer].filter { !$0.isEmpty }.joined(separator: " · "))
            .toolbar {
                if session.parent == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { store.toggleChanges() } label: {
                            Label(L("Changes"), systemImage: "plus.forwardslash.minus")
                        }
                        .help(store.changesShown ? L("Hide Changes (⌥⌘0)") : L("Show Changes (⌥⌘0)"))
                        .disabled(store.agents.phase != .ready)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button(L("Rename")) { store.startRename(session: session.ref) }
                            SessionActionsMenu(store: store, session: session)
                            if session.canKeep {
                                Button(L("Keep as Its Own Session")) { store.agentsDo { $0.keepAsOwn(session.ref) } }
                            }
                            Divider()
                            Button(L("Open on the Web")) { store.actions.openAgentsOnTheWeb() }
                            Divider()
                            Button(L("Delete…"), role: .destructive) { store.confirmingSessionDelete = session.ref }
                        } label: {
                            Label(L("Session actions"), systemImage: "ellipsis")
                        }
                        .menuIndicator(.hidden)
                        .tint(.ink)
                        .help(L("Session actions"))
                    }
                }
            }
    }

    private func content(_ session: SessionState) -> some View {
        VStack(spacing: 0) {
            if place == .beside { besideHeader(session) }
            if store.connection != .online && place == .window { ConnectionBanner(store: store) }
            if let parent = session.parent { subAgentBar(session, parent: parent) }
            switch store.agents.phase {
            case .signInAgain:
                AgentsSignInCard(store: store).frame(maxWidth: 420).padding(gutter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                computerBanner(session)
                SessionNotices(store: store, session: session)
                transcript(session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ChatBackdrop())
        .overlay { if dropping { dropTarget } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !session.readOnly else { return false }
            store.attach(urls, to: session.ref)
            return true
        } isTargeted: { dropping = $0 && !session.readOnly }
    }

    private var dropTarget: some View {
        ZStack {
            Color.page.opacity(0.95)
            VStack(spacing: 10) {
                Image(systemName: "paperclip").textFont(26)
                Text(L("Drop files to attach")).textFont(15, .medium)
            }.foregroundStyle(Color.brand)
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Color.brandSolid, lineWidth: 2).padding(8))
        .allowsHitTesting(false)
    }

    private func besideHeader(_ session: SessionState) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: session.title).textFont(13, .semibold).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: [session.folder, session.computer].filter { !$0.isEmpty }.joined(separator: " · "))
                        .textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(L("Open Session")) { store.openSession(session.ref) }.buttonStyle(AppButtonStyle())
                    .fixedSize()
                IconButton(symbol: "xmark", label: L("Close Panel"), size: 11) { store.closeBeside() }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
        }
    }

    private func subAgentBar(_ session: SessionState, parent: AgentRef) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { store.agentsActions?.open(parent, in: place) } label: {
                    Label(L("Back"), systemImage: "chevron.left").textFont(12, .medium)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("[", modifiers: .command)
                .help(L("Back to the session (⌘[)"))
                Text(L("Sub-agent: it is read, not written to.")).textFont(12).foregroundStyle(Color.inkMuted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
        }
        .background(Color.sunken)
    }

    @ViewBuilder private func computerBanner(_ session: SessionState) -> some View {
        let status = store.computerStatus(session.ref)
        if let status, status != .online {
            banner(symbol: "desktopcomputer.trianglebadge.exclamationmark",
                   text: L("\(session.computer): \(computerStatusWord(status)). What was loaded stays readable."))
        } else if session.link == .offline {
            banner(symbol: "wifi.slash", text: L("The session can't be reached. What was loaded stays readable."))
        } else if session.link == .connecting && session.phase == .ready {
            banner(symbol: "arrow.triangle.2.circlepath", text: L("Connecting…"))
        }
    }

    private func banner(symbol: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color.warn).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .textFont(12)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Color.sunken)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func transcript(_ session: SessionState) -> some View {
        switch session.phase {
        case .loading:
            ProgressView(L("Loading the session…")).controlSize(.small).textFont(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            PlaceholderView(symbol: "exclamationmark.triangle", title: L("This session couldn't be loaded"),
                            detail: L("Check that its computer is online and try again."), button: L("Try Again")) {
                store.agentsActions?.open(session.ref, in: place)
            }
        case .ready:
            if session.transcript.messages.isEmpty {
                PlaceholderView(symbol: "terminal", title: L("Nothing here yet"),
                                detail: session.readOnly ? nil : L("Tell the agent what to do."))
            } else {
                TranscriptView(store: store, place: place)
                    .environment(\.agentContext, AgentContext(ref: session.ref, place: place))
                    .foldPlace(session.draftKey)
                    // A new view per session: the scroll position does not carry over.
                    .id(session.ref)
            }
            VStack(alignment: .leading, spacing: 8) {
                TurnStatus(turn: session.turn)
                if let background = session.background { BackgroundWork(background: background) }
                if !session.plan.isEmpty { PlanView(plan: session.plan).foldPlace(session.draftKey) }
                if !session.queued.isEmpty {
                    QueuedView(queued: session.queued) { store.agentsActions?.withdraw($0, of: session.ref) }
                }
                if !session.readOnly { ComposerView(store: store, place: place) }
            }
            .frame(maxWidth: Metrics.column)
            .padding(.horizontal, gutter).padding(.bottom, 14).padding(.top, 4)
        }
    }
}

/// How the turn stands, above the composer.
private struct TurnStatus: View {
    let turn: AgentSession.Turn

    var body: some View {
        switch turn {
        case .idle: EmptyView()
        case .running:
            line { LiveDot() } text: { L("Working…") }
        case .waiting:
            line { Image(systemName: "hand.raised.fill").textFont(11).foregroundStyle(Color.warn) } text: { L("Waiting for you") }
        case .retrying(let attempt, let message):
            let number = String(attempt)
            line {
                Image(systemName: "arrow.clockwise").textFont(11).foregroundStyle(Color.warn)
            } text: {
                L("Retrying (attempt \(number)): \(message)")
            }
        case .failed(let reason):
            FailureView(failure: FailureState(reason: reason.isEmpty ? L("No reason was given.") : reason,
                                              canRetry: false, title: L("The turn failed")), retry: {})
        }
    }

    private func line<Mark: View>(@ViewBuilder mark: () -> Mark, text: () -> String) -> some View {
        HStack(spacing: 8) {
            mark()
            Text(verbatim: text()).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(3)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Sub-agents still at work although the turn is over.
private struct BackgroundWork: View {
    let background: AgentBackground

    var body: some View {
        let running = String(background.running), waiting = String(background.waiting)
        HStack(spacing: 8) {
            LiveDot()
            Text(verbatim: background.waiting > 0
                 ? L("Sub-agents still working in the background: \(running), waiting for you: \(waiting)")
                 : L("Sub-agents still working in the background: \(running)"))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The agent's own plan, folded to one line until opened.
private struct PlanView: View {
    let plan: [AgentPlanItem]
    private var fold = Fold("plan")
    @Environment(\.textScale) private var scale

    init(plan: [AgentPlanItem]) { self.plan = plan }

    var body: some View {
        let open = fold.isOpen()
        let count = PlanSummary.count(plan)
        let done = String(count.done), total = String(count.of)
        VStack(alignment: .leading, spacing: 0) {
            Button { fold.set(!open) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist").textFont(12).foregroundStyle(Color.inkMuted)
                    Text(L("Plan")).textFont(13, .medium)
                    Text(L("\(done) of \(total)")).textFont(11).monospacedDigit().foregroundStyle(Color.inkFaint).fixedSize()
                    if !open, let current = PlanSummary.current(plan) {
                        Text(InlineMarkdown.codeOnly(current, codeSize: (11 * scale).rounded())).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
            if open {
                Divider()
                // A long plan scrolls in its own space and leaves the transcript its room.
                if plan.count > 7 {
                    ScrollView { items }.frame(height: (170 * scale).rounded())
                } else {
                    items
                }
            }
        }
        .card(radius: Radius.md)
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(plan.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(item.state)).textFont(11)
                        .foregroundStyle(item.state == .running ? Color.brand : .inkFaint)
                        .frame(width: 14)
                        .accessibilityLabel(word(item.state))
                    Text(InlineMarkdown.codeOnly(item.text, codeSize: (11 * scale).rounded())).textFont(12)
                        .foregroundStyle(item.state == .done || item.state == .cancelled ? Color.inkFaint : .ink)
                        .strikethrough(item.state == .cancelled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func symbol(_ state: AgentPlanItem.State) -> String {
        switch state {
        case .pending: "circle"
        case .running: "circle.dotted.circle"
        case .done: "checkmark.circle.fill"
        case .cancelled: "minus.circle"
        }
    }

    private func word(_ state: AgentPlanItem.State) -> String {
        switch state {
        case .pending: L("To do")
        case .running: L("In progress")
        case .done: L("Done")
        case .cancelled: L("Cancelled")
        }
    }
}

/// Messages waiting for the running turn.
private struct QueuedView: View {
    let queued: [AgentQueued]
    let withdraw: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Waiting for the agent to finish")).textFont(11, .semibold).foregroundStyle(Color.inkFaint)
                .accessibilityAddTraits(.isHeader)
            ForEach(queued) { message in
                let files = String(message.files)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: message.text).textFont(12).lineLimit(2)
                        if message.files > 0 {
                            Label(L("Files: \(files)"), systemImage: "paperclip").textFont(11)
                                .foregroundStyle(Color.inkFaint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L("Withdraw")) { withdraw(message.id) }.buttonStyle(AppButtonStyle()).fixedSize()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .card(radius: Radius.md, fill: .sunken)
    }
}
