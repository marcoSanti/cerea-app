import CereaCore
import SwiftUI

/// "In this chat": what was made here, then the chat's helpers, background work, agent sessions and
/// schedules, with what is finished or archived folded away (the web interface's panel).
struct ChatPanelList: View {
    @Bindable var store: MacStore
    /// A helper or a task that is asked about before it is deleted.
    @State private var removing: Removal?
    /// The session asked about, and where the row stood when its question was opened: it stays there.
    @State private var askedSession: AgentRef?
    @State private var askedFold = WorkFold.open

    private struct Removal { var row: ChatPanelRow; var title: String }

    init(store: MacStore) { self.store = store }

    private var items: ChatItems { store.transcript.items }
    /// Nil until the chat on screen is the one that was read.
    private var chat: String? { store.transcript.chat == store.selection ? store.selection : nil }

    @MainActor private var model: ChatWorkModel? {
        guard let chat, !chat.hasPrefix("new-"), let context = store.pages else { return nil }
        return store.resourceView.model(context, "chat-work/\(chat)") { ChatWorkModel($0, conversation: chat) }
    }

    @MainActor private var schedules: [CereaCore.Schedule] {
        guard let chat, let context = store.pages, store.canScheduleChats else { return [] }
        return store.schedules(context).schedules.filter { $0.posts(into: chat) }
    }

    private func found(_ ref: AgentRef) -> ChatSessionState? {
        store.agents.hidden ? nil : store.agents.chatSessions[ref]
    }

    private var asked: (row: ChatPanelRow, fold: WorkFold)? {
        if let removing { return (removing.row, askedFold) }
        if let askedSession, store.confirmingSessionDelete == askedSession { return (.session(askedSession), askedFold) }
        return nil
    }

    @MainActor private var lists: ChatPanelLists {
        let work: ChatWorkList = store.sampleChatWork ?? model?.list ?? ChatWorkList()
        let sessions = store.transcript.sessions
        let finished = sessions.map(\.ref).filter { found($0)?.finished == true }
        // One whose computer was removed stays, and says so.
        let gone = sessions.map(\.ref).filter { found($0)?.state == .missing && store.agents.computer($0.computer) != nil }
        return ChatPanelLists(work, sessions: sessions, finished: Set(finished), gone: Set(gone), asked: asked)
    }

    /// The work is read again when this changes: a reply starts or ends, one of its helpers does, or
    /// the feed says something of the chat's work.
    @MainActor private var reading: String {
        let work = store.transcript.work
        let helpers: [String] = (store.transcript.messages.last?.blocks ?? []).compactMap { block in
            if case .subAgent(let agent) = block { return "\(agent.id) \(agent.state)" }
            return nil
        }
        let parts: [String] = [chat ?? "", "\(store.composer.streaming)", "\(work.working)", "\(work.needsYou)"]
        return (parts + helpers).joined(separator: "/")
    }

    /// Once, and then every few seconds while something works.
    @MainActor private func read() async {
        guard let model else { return }
        await model.load()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled && model.running { await model.load() }
        }
    }

    /// Read once for a chat, and again when the schedules change.
    @MainActor private var schedulesReading: String {
        "\(chat ?? "")/\(store.canScheduleChats)/\(store.pages?.schedulesRevision ?? 0)"
    }

    @MainActor private func readSchedules() async {
        guard chat != nil, store.canScheduleChats, let context = store.pages else { return }
        await store.schedules(context).load()
    }

    var body: some View {
        // A stack, so that the reading goes on while what is shown changes.
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: reading) { await read() }
            .task(id: schedulesReading) { await readSchedules() }
            .confirmationDialog(L("Delete “\(removing?.title ?? "")” and its transcript?"),
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { removal in
                Button(L("Delete"), role: .destructive) { delete(removal.row) }
            }
    }

    @ViewBuilder private var content: some View {
        let lists = self.lists
        let schedules = self.schedules
        let made = !items.order.isEmpty || !items.dashboards.isEmpty
        let phase: CereaCore.ListPhase? = model?.phase
        let failed = isFailed(phase)
        if !made && lists.isEmpty && schedules.isEmpty && !failed {
            if phase == .loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PanelMessage(text: L("Nothing has been made in this chat yet."), symbol: "tray")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if made {
                        if !lists.isEmpty || !schedules.isEmpty { heading(L("Made Here")) }
                        ForEach(items.order, id: \.self) { itemRow($0) }
                        ForEach(items.dashboards) { dashboard($0) }
                    }
                    sections(lists)
                    if !schedules.isEmpty, let chat {
                        ChatScheduleRows(store: store, chat: chat) {}.padding(.horizontal, -8)
                    }
                    if failed { loadFailed }
                    if let problem = model?.problem {
                        Text(LiveMapping.words(problem)).textFont(12).foregroundStyle(Color.danger).padding(8)
                    }
                    folds(lists)
                }
                .padding(8)
            }
        }
    }

    private func isFailed(_ phase: CereaCore.ListPhase?) -> Bool {
        if case .failed? = phase { return true }
        return false
    }

    @ViewBuilder private func sections(_ lists: ChatPanelLists) -> some View {
        if !lists.open.subAgents.isEmpty {
            heading(L("Helpers"))
            ForEach(lists.open.subAgents) { helperRow($0) }
        }
        if !lists.open.tasks.isEmpty {
            heading(L("Background Work"))
            ForEach(lists.open.tasks) { taskRow($0) }
        }
        if !lists.open.sessions.isEmpty {
            heading(L("Agent Sessions"))
            ForEach(lists.open.sessions) { sessionRow($0) }
        }
    }

    @ViewBuilder private func folds(_ lists: ChatPanelLists) -> some View {
        if !lists.completed.isEmpty {
            let count = lists.completed.count
            fold(L("Completed (\(count))"), lists.completed, $store.panelCompletedShown)
        }
        if !lists.archived.isEmpty {
            let count = lists.archived.count
            fold(L("Archived (\(count))"), lists.archived, $store.panelArchivedShown)
        }
    }

    private func fold(_ title: String, _ part: ChatPanelLists.Part, _ shown: Binding<Bool>) -> some View {
        DisclosureGroup(isExpanded: shown) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(part.subAgents) { helperRow($0) }
                ForEach(part.tasks) { taskRow($0) }
                ForEach(part.sessions) { sessionRow($0) }
            }
        } label: {
            Text(verbatim: title).textFont(12).foregroundStyle(Color.inkMuted)
        }
        .padding(.horizontal, 8).padding(.top, 8)
    }

    private func heading(_ title: String) -> some View {
        Text(title).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private var loadFailed: some View {
        HStack(spacing: 8) {
            Text(L("Background work could not be loaded.")).textFont(12).foregroundStyle(Color.inkMuted)
            Button(L("Try Again")) {
                let model = self.model
                Task { await model?.load() }
            }
            .buttonStyle(.link).textFont(12)
        }
        .padding(8)
    }

    private func open(_ subject: WorkTranscriptModel.Subject, title: String) {
        store.present(.work(ShownWork(chat: chat ?? "", subject: subject), title: title))
    }

    @MainActor private func ask(_ row: ChatPanelRow, _ title: String) {
        askedFold = lists.fold(of: row)
        removing = Removal(row: row, title: title)
    }

    @MainActor private func delete(_ row: ChatPanelRow) {
        let model = self.model
        Task {
            switch row {
            case .task(let id): await model?.delete(task: id)
            case .helper(let id): await model?.delete(subAgent: id)
            case .session: break
            }
        }
    }

    @MainActor private func helperRow(_ agent: SubAgent) -> some View {
        let model = self.model
        let running = agent.status == "running"
        let detail = [WorkWords.state(agent.status), agent.model].compactMap { $0 }.joined(separator: " · ")
        let mark: ChatRowState.Mark = running ? .live : agent.status == "waiting" ? .waiting : ChatRowState.Mark.none
        return PanelRow(symbol: agent.kind == "research" ? "magnifyingglass" : "person.2", title: agent.title,
                        detail: detail, mark: mark, hint: L("Open \(agent.title)"),
                        open: { open(.subAgent(agent.uuid), title: agent.title) }) {
            if running, store.pages?.sendingMovesHelpers != true {
                Button(L("Continue in Background")) { Task { await model?.toBackground(subAgent: agent.uuid) } }
                    .disabled(model?.busy.contains(agent.uuid) == true)
            }
        }
        .contextMenu {
            Button(agent.archived == true ? L("Unarchive") : L("Archive")) {
                Task { await model?.setArchived(subAgent: agent.uuid, agent.archived != true) }
            }
            .disabled(running)
            Button(L("Delete…"), role: .destructive) { ask(.helper(agent.uuid), agent.title) }
                .disabled(running)
        }
    }

    @MainActor private func taskRow(_ task: CereaCore.BackgroundTask) -> some View {
        let model = self.model
        let running = task.state.known == .running || task.state.known == .needs_user
        let detail = [WorkWords.state(task.state.raw), running ? task.progress?.activity : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let mark: ChatRowState.Mark = task.state.known == .running ? .live
            : task.state.known == .needs_user ? .waiting : ChatRowState.Mark.none
        return PanelRow(symbol: "list.bullet", title: task.title, detail: detail, mark: mark,
                        hint: L("Open \(task.title)"), open: { open(.task(task.id), title: task.title) }) {
            if running {
                Button(L("Stop")) { Task { await model?.stop(task: task.id) } }
                    .disabled(model?.busy.contains(task.id) == true)
                    .accessibilityLabel(L("Stop \(task.title)"))
            } else if task.state.known == .interrupted {
                Button(L("Resume")) {
                    // The web interface's words: an ordinary message. The reply is what to look at then.
                    if store.chatActions.sendBare(L("Continue the background task “\(task.title)” from where it stopped.")) {
                        store.closePage()
                    }
                }
                .disabled(store.composer.streaming)
            }
        }
        .contextMenu {
            Button(task.archived == true ? L("Unarchive") : L("Archive")) {
                Task { await model?.setArchived(task: task.id, task.archived != true) }
            }
            .disabled(running)
            Button(L("Delete…"), role: .destructive) { ask(.task(task.id), task.title) }
                .disabled(running)
        }
    }

    /// A click follows the session beside the chat, as from its card. Without coding agents it is
    /// only the record.
    @MainActor private func sessionRow(_ session: ChatStartedSession) -> some View {
        let ref = session.ref
        let state: AgentChatSession.State? = found(ref)?.state
        let computer = store.agents.computer(ref.computer)
        let removed = store.agents.ready && computer == nil
        let live = !store.agents.hidden && computer != nil && state != .signInAgain
        let listed: AgentRow? = store.agents.row(ref)
        let name = session.computer.isEmpty ? computer?.name ?? "" : session.computer
        var detail = [name, session.folder].filter { !$0.isEmpty }.joined(separator: " › ")
        if removed { detail = [detail, L("Computer removed")].filter { !$0.isEmpty }.joined(separator: " · ") }
        let title = session.title.isEmpty ? listed?.title ?? "" : session.title
        let follow: (() -> Void)? = live ? { store.follow(ref) } : nil
        return PanelRow(symbol: "chevron.left.forwardslash.chevron.right", title: title, detail: detail,
                        state: removed ? nil : state, hint: L("Follow \(title) beside the chat"), open: follow) { EmptyView() }
            .contextMenu {
                if live {
                    Button(L("Open Session")) { store.openSession(ref) }
                    if listed?.canKeep == true {
                        Button(L("Keep as Its Own Session")) { store.agentsDo { $0.keepAsOwn(ref) } }
                    }
                    if listed != nil {
                        Button(L("Delete…"), role: .destructive) {
                            askedFold = lists.fold(of: .session(ref))
                            askedSession = ref
                            store.confirmingSessionDelete = ref
                        }
                    }
                }
            }
    }

    @ViewBuilder private func itemRow(_ item: ChatItem) -> some View {
        switch item {
        case .artifact(let identifier):
            if let artifact = items.artifact(identifier) {
                let version = artifact.latest
                line(item, symbol: version.type.symbol, title: version.title,
                     detail: detail(item, version.type.label, artifact.versions.count, deleted: version.deleted),
                     save: version.deleted || !version.complete
                        || (version.partial && items.wholeKey(identifier) == nil) ? nil : { save(identifier, version) })
            }
        case .file(let name):
            if let made = items.file(name) {
                let file = made.latest.file(named: made.name, conversation: store.transcript.chat ?? "")
                line(item, symbol: "doc", title: (name as NSString).lastPathComponent,
                     detail: detail(item, L("File"), made.versions.count, deleted: false),
                     save: file.ref == nil ? nil : { store.actions.saveLive(file) })
            }
        }
    }

    /// One that builds on a deleted version is asked of the server first.
    private func save(_ identifier: String, _ version: ArtifactVersion) {
        func write(_ content: String) {
            store.actions.saveData(artifactFileName(identifier: identifier, kind: version.type,
                                                    language: version.language, content: content), Data(content.utf8))
        }
        guard version.partial else { return write(version.content) }
        Task {
            if let content = await store.chatActions.wholeArtifact?(identifier) {
                write(content)
            } else {
                store.hint = L("The whole text of this version couldn't be loaded.")
            }
        }
    }

    private func detail(_ item: ChatItem, _ kind: String, _ versions: Int, deleted: Bool) -> String {
        var parts = [kind]
        if let size = items.size(of: item) {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if let date = items.date(of: item) { parts.append(date.formatted(.relative(presentation: .named))) }
        if versions > 1 { parts.append(L("\(versions) versions")) }
        if deleted { parts.append(L("Deleted")) }
        return parts.joined(separator: " · ")
    }

    /// A dashboard is a site of its own with its own sign-in: it opens in the browser.
    private func dashboard(_ dashboard: Dashboard) -> some View {
        Button { store.actions.openLink(dashboard.url) } label: {
            HStack(spacing: 10) {
                Image(systemName: "chart.xyaxis.line").textFont(14).foregroundStyle(Color.inkMuted).frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: dashboard.label).textFont(13).lineLimit(1).truncationMode(.middle)
                    Text(L("Experiment dashboard, opens in the browser")).textFont(11)
                        .foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right.square").textFont(12).foregroundStyle(Color.inkFaint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .help(dashboard.url.absoluteString)
    }

    private func line(_ item: ChatItem, symbol: String, title: String, detail: String, save: (() -> Void)?) -> some View {
        HStack(spacing: 4) {
            Button { store.open(item) } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).textFont(14).foregroundStyle(Color.inkMuted).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title).textFont(13).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle())
            if let save {
                IconButton(symbol: "arrow.down.circle", label: L("Save \(title)"), size: 13, action: save)
            }
        }
    }
}

/// A helper, a task or a session in the list: what it is and how it stands, and what can be done.
private struct PanelRow<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    var mark = ChatRowState.Mark.none
    var state: AgentChatSession.State? = nil
    let hint: String
    /// Nil: there is nothing to open.
    let open: (() -> Void)?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let open {
                Button(action: open) { line }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityHint(hint)
            } else {
                line
            }
            HStack(spacing: 10) { actions }
                .buttonStyle(.link).textFont(11)
                .padding(.leading, 38)
        }
    }

    private var line: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).textFont(14).foregroundStyle(Color.inkMuted).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).textFont(13).lineLimit(1).truncationMode(.tail)
                Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            // The words beside it say the same.
            MarkView(mark: mark).accessibilityHidden(true)
            if let state { AgentSessionStatePill(state: state) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
