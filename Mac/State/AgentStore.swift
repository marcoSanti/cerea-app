import CereaCore
import Foundation

/// What the screens do with agent sessions.
extension MacStore {
    /// The store is only used on the main thread, but is not marked so: the engine's actions are.
    func agentsDo(_ act: @MainActor (any AgentsActions) -> Void) {
        MainActor.assumeIsolated {
            if let actions = agentsActions { act(actions) }
        }
    }

    /// The row of the sidebar that stands for what the window shows.
    var sidebarKey: SidebarKey? {
        if page != nil { return nil }
        if let open = openHead { return .session(open.top) }
        return selection.map(SidebarKey.chat)
    }

    /// The sessions the lists may show: not those put away with an archived chat, but the one on screen.
    var knownSessions: [AgentRow] {
        if agents.hidden || agents.phase == .signInAgain { return [] }
        return agents.sessions.filter { !$0.putAway || $0.id == openHead?.top }
    }

    var foundSessions: [AgentRow] { AgentSidebar.matching(knownSessions, search) }

    var sidebarOrder: [SidebarKey] {
        AgentSidebar.order(
            projects: sidebar.projects.map(\.id), open: openProjects, chats: sidebar.chats, sessions: knownSessions,
            tree: computersOpen ? AgentSidebar.tree(agents.computers, knownSessions, closed: closedComputers,
                                                    opened: openSessionChildren) : [],
            found: search.isEmpty ? nil : (found, foundSessions))
    }

    func choose(_ key: SidebarKey) {
        switch key {
        case .chat(let id): select(id)
        case .session(let ref): openSession(ref)
        }
    }

    /// The window shows this session.
    func openSession(_ ref: AgentRef) {
        if !mayLeaveFile({ [weak self] in self?.openSession(ref) }) { return }
        goes(to: .session(ref))
        putPageAway()
        editing = nil
        hint = nil
        panel = nil
        agentsDo { $0.open(ref, in: .window) }
    }

    /// The session and its permissions, once a changed file is dealt with.
    @MainActor func openPermissions(_ ref: AgentRef) {
        if !mayLeaveFile({ [weak self] in self?.openPermissions(ref) }) { return }
        openSession(ref)
        code.sheet = .permissions(ref)
    }

    /// Back to the chat.
    func leaveSession() {
        // At once, so no frame shows the session under another row.
        if agentSession != nil {
            agentSession = nil
            agentChanges = nil
        }
        // Also when the one just asked for is not on screen yet.
        agentsDo { $0.open(nil, in: .window) }
    }

    func follow(_ ref: AgentRef) {
        if !mayLeaveFile({ [weak self] in self?.follow(ref) }) { return }
        page = nil
        panel = nil
        agentsDo { $0.open(ref, in: .beside) }
    }

    func closeBeside() {
        guard agentBeside != nil else { return }
        agentBeside = nil
        agentsDo { $0.open(nil, in: .beside) }
    }

    func session(in place: AgentPlace) -> SessionState? { place == .window ? agentSession : agentBeside }

    func computerStatus(_ ref: AgentRef) -> AgentComputer.Status? { agents.computer(ref.computer)?.status }

    func canSend(_ session: SessionState) -> Bool {
        session.canSend(drafts[session.draftKey], computerStatus(session.ref))
    }

    func sendToSession(in place: AgentPlace) {
        guard let session = session(in: place), canSend(session) else { return }
        let key = session.draftKey
        let text = drafts[key].trimmingCharacters(in: .whitespacesAndNewlines)
        drafts[key] = ""
        if sessionCommand(text, session) { return }
        if place == .window { sessionToBottom += 1 } else { besideToBottom += 1 }
        var taken = false
        agentsDo { taken = $0.send(text, to: session.ref) }
        if !taken { drafts[key] = text }
    }

    /// The command that waits runs.
    func runCommand(_ command: AgentCommandConfirm, of ref: AgentRef) {
        agentsDo { $0.confirmCommand(command.id, of: ref) }
    }

    /// It does not: what was typed is the draft again.
    func cancelCommand(_ command: AgentCommandConfirm, of ref: AgentRef) {
        var text: String?
        agentsDo { text = $0.cancelCommand(command.id, of: ref) }
        if let text { drafts.giveBack(text, to: ref.draftKey) }
    }

    /// The engine keeps the state and asks of the sessions whose cards the chat shows.
    func watchSessionCards() {
        let cards = SessionCards(transcript.messages)
        if cards != sessionCards { sessionCards = cards }
        agentsDo { $0.watch(Set(cards.latest.keys)) }
    }

    func startSession(computer: String? = nil, folder: String? = nil) {
        guard !agents.hidden else { return }
        startText = ""
        keyboard.wentElsewhere()
        agentsDo { $0.beginStart(computer: computer, folder: folder) }
    }

    /// Edits a session's title in the sidebar, showing the row first.
    func startRename(session ref: AgentRef, inComputers: Bool = false) {
        // One that is not listed has no row to edit.
        guard agents.row(ref) != nil else { return }
        columns = .all
        var inComputers = inComputers
        if !search.isEmpty, !foundSessions.contains(where: { $0.id == ref }) { search = "" }
        // A session a chat started has no row in the list: it is renamed under "Computers".
        if search.isEmpty, !AgentSidebar.listed(knownSessions).contains(where: { $0.id == ref }) { inComputers = true }
        if inComputers, search.isEmpty {
            computersOpen = true
            closedComputers.remove(ref.computer)
            if let folder = agents.row(ref)?.folderID { closedComputers.remove(ref.computer + "/" + folder) }
        }
        keyboard.wentElsewhere()
        renamingSession = SessionRename(ref: ref, inComputers: inComputers && search.isEmpty)
    }

    func renameSession(_ ref: AgentRef, to title: String?) {
        guard renamingSession?.ref == ref else { return }
        renamingSession = nil
        let new = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !new.isEmpty, new != agents.row(ref)?.title { agentsDo { $0.rename(ref, to: new) } }
    }

    func deleteSession(_ ref: AgentRef) {
        var drafts = self.drafts
        drafts.remove(ref.draftKey)
        self.drafts = drafts
        agentsDo { $0.delete(ref) }
    }

    func sessionTitle(_ ref: AgentRef) -> String {
        agents.row(ref)?.title ?? (openHead?.ref == ref ? openHead?.title : nil) ?? ""
    }

    var changesShown: Bool { openHead != nil && agentChanges != nil && panel == nil }

    func toggleChanges() {
        guard let open = openHead, !open.readOnly else { return }
        if !mayLeaveFile({ [weak self] in self?.toggleChanges() }) { return }
        // Under a page they are there and not seen: closing it shows them.
        let covered = panel != nil
        panel = nil
        if covered, agentChanges != nil || code.tab != nil { return }
        // Another tab of the panel is open: this asks for the changes.
        code.tab = nil
        agentsDo { $0.showChanges(agentChanges == nil ? .session : nil) }
    }

    /// "Stop": the session on screen, the reply of the chat, or the session beside it.
    var stoppable: Bool {
        if page != nil { return false }
        if let open = openHead { return open.busy && !open.readOnly }
        return composer.streaming || besideHead?.busy == true
    }

    func stopWhatRuns() {
        if let open = openHead {
            if open.busy, !open.readOnly { agentsDo { $0.stop(open.ref) } }
        } else if composer.streaming {
            actions.stop()
        } else if let beside = besideHead, beside.busy {
            agentsDo { $0.stop(beside.ref) }
        }
    }

    func openSessionChanged(_ old: SessionHead?) {
        guard old?.ref != openHead?.ref else { return }
        // One the engine opened, as a session just started.
        if let ref = openHead?.ref, page == nil, !retracing, visits.current != .session(ref) {
            visits.visit(.session(ref), from: old.map { .session($0.ref) } ?? .chat(selection))
        }
        find.close()
        panel = nil
        editing = nil
        hint = nil
        // The new session is there: ready to go on writing.
        if agents.start != nil, openHead != nil { focusComposer += 1 }
    }

    func agentsChanged(_ old: AgentsViewState) {
        // Kept while the sheet is only hidden for a sign-in.
        if old.start != nil, agents.start == nil, agents.phase != .signInAgain { startText = "" }
        if let renaming = renamingSession, agents.row(renaming.ref) == nil { renamingSession = nil }
        // Deleted, here or elsewhere: not one of a computer that is only out of reach.
        if agents.phase == .ready, old.sessions != agents.sessions {
            let left = Set(agents.sessions.map(\.id))
            for row in old.sessions where !left.contains(row.id) && agents.computer(row.id.computer)?.status == .online {
                visits.forget(.session(row.id))
            }
        }
    }
}
