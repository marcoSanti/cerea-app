#if DEBUG
import AppKit
import CereaCore
import Foundation

/// Answers the screens' actions with sample data, so the app can be used without a server.
@MainActor
final class SampleDriver {
    let store: MacStore
    private var transcripts: [String: TranscriptState] = [:]
    private var typing: Task<Void, Never>?
    private var serial = 0

    init(store: MacStore) {
        self.store = store
        reset()
        wireActions()
    }

    func reset() {
        typing?.cancel()
        transcripts = [:]
        store.phase = .signedIn
        store.pages = nil
        store.resourceView.forget()
        store.connection = .online
        store.account = Samples.account
        store.sidebar = SidebarState(projects: Samples.projects, chats: Samples.chats)
        store.starters = Samples.starters
        store.composer = Samples.composer
        store.chatActions = Samples.chatActions
        store.shownWork = nil
        store.sampleChatWork = nil
        store.panelCompletedShown = false
        store.panelArchivedShown = false
        store.sampleWork = nil
        store.sampleDictating = false
        store.sampleRail = nil
        store.sampleRidge = nil
        store.sampleStill = false
        store.notifications = NotificationSettings()
        store.selection = nil
        store.fileEdit = nil
        store.sampleProblems = nil
        store.sampleMarking = false
        store.panel = nil
        store.editor = nil
        store.discardAsked = false
        store.artifactFills = false
        store.samplePanel = true
        store.transcript = TranscriptState()
        store.drafts = Drafts()
        store.search = ""
        store.renaming = nil
        store.editing = nil
        store.answers = [:]
        store.projectsOpen = false
        store.openProjects = []
        store.visits = VisitHistory(.chat(nil))
        store.hint = nil
        store.columns = .automatic
        store.hovered = nil
        store.dropTargeted = false
        store.settingsTab = .general
        store.confirmingDelete = nil
        store.picked.clear()
        store.paletteShown = false
        store.chatsTab = nil
        store.deletingChats = nil
        store.archivingChats = nil
        store.pages = nil
        store.computer = Samples.computer
        store.computerActions = self
        store.computerLogOpen = false
        store.loginItem = .off
        store.loginItemRefused = false
        store.agentSession = nil
        store.agentBeside = nil
        store.agentChanges = nil
        store.agents = AgentsViewState()
        store.agentsActions = self
        store.computersOpen = false
        store.closedComputers = []
        store.renamingSession = nil
        store.confirmingSessionDelete = nil
        store.startText = ""
    }

    private func nextID() -> String { serial += 1; return "new-\(serial)" }

    private func show(_ id: String?) {
        guard let id else { store.transcript = TranscriptState(); store.composer.streaming = false; return }
        var shown = transcripts[id] ?? Samples.transcript(id)
        shown.chat = id
        shown.rail = shown.messages.filter { $0.role == .user && $0.origin != "wake" }
            .map { RailTick(id: $0.id, question: MessageRail.collapse($0.text)) }
        store.transcript = shown
        store.composer.streaming = store.transcript.messages.last?.streaming == true
        store.composer.canQueue = store.composer.streaming
        store.composer.waiting = []
    }

    private func keep() {
        if let id = store.selection { transcripts[id] = store.transcript }
    }

    private func change(_ message: String, _ edit: (inout MessageState) -> Void) {
        guard let i = store.transcript.messages.firstIndex(where: { $0.id == message }) else { return }
        edit(&store.transcript.messages[i])
        keep()
    }

    private func chat(_ id: String, _ edit: (inout ChatRowState) -> Void) {
        guard let i = store.sidebar.chats.firstIndex(where: { $0.id == id }) else { return }
        edit(&store.sidebar.chats[i])
    }

    private func stream(into message: String) {
        typing?.cancel()
        store.composer.streaming = true
        store.composer.canQueue = true
        let chatID = store.selection
        if let chatID { chat(chatID) { $0.mark = .live } }
        let words = "This is a sample reply, typed a few words at a time so the transcript can be tried: scroll up while it writes, and it stays where you put it; come back to the end, and it follows again.".split(separator: " ")
        typing = Task { [weak self] in
            var text = ""
            for word in words {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self, self.store.selection == chatID else { break }
                text += (text.isEmpty ? "" : " ") + word
                self.change(message) { $0.blocks = [.markdown(text)] }
            }
            guard let self else { return }
            self.change(message) { $0.streaming = false }
            self.store.composer.streaming = false
            if let chatID { self.chat(chatID) { $0.mark = .none } }
        }
    }

    private func wireActions() {
        var actions = MacActions()
        actions.fetch = { SampleArtifacts.url(for: $0.name) }
        actions.officePreview = { SampleArtifacts.preview(for: $0.ref.versionID) }
        actions.copyData = { name, data in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent((name as NSString).lastPathComponent)
            return (try? data.write(to: url)) == nil ? nil : url
        }
        actions.copyFile = { _, url in url }
        actions.open = { [weak self] in self?.show($0) }
        actions.rename = { [weak self] id, title in self?.chat(id) { $0.title = title } }
        actions.move = { [weak self] id, project in self?.chat(id) { $0.projectID = project } }
        actions.delete = { [weak self] id, _ in
            guard let self else { return }
            store.sidebar.chats.removeAll { $0.id == id }
            store.drafts.remove(id)
            if store.selection == id { store.select(nil) }
        }
        actions.reveal = { [weak self] chat, message in
            self?.store.select(chat)
            self?.store.scrollTarget = message
        }
        actions.regenerateTitle = { [weak self] id in self?.chat(id) { $0.title = "A new title for this chat" } }
        actions.act = { [weak self] action, ids, _, done in
            guard let self else { return }
            for id in ids {
                switch action {
                case .archive, .delete: store.sidebar.chats.removeAll { $0.id == id }
                case .unarchive: break
                case .move(let project): chat(id) { $0.projectID = project }
                }
            }
            if let open = store.selection, action == .delete, ids.contains(open) { store.select(nil) }
            done([])
        }
        actions.reload = { [weak self] in
            self?.store.connection = .online
            self?.store.sidebar.phase = .loaded
        }
        actions.loadEarlier = { [weak self] in self?.store.transcript.hasEarlier = false }
        actions.send = { [weak self] text in
            guard let self else { return false }
            // While a reply is written it waits.
            if store.composer.streaming {
                store.composer.waiting.append(LiveWaiting(id: nextID(), text: text, files: store.composer.attachments.count))
                store.composer.attachments = []
                return true
            }
            if store.selection == nil {
                let id = nextID()
                store.sidebar.chats.insert(ChatRowState(id: id, title: String(text.prefix(60)), updated: Date()), at: 0)
                transcripts[id] = TranscriptState()
                store.selection = id
                store.transcript = TranscriptState(chat: id)
            }
            let files = store.composer.attachments.map { FileState(id: $0.id, name: $0.name, detail: $0.detail) }
            store.composer.attachments = []
            store.transcript.messages.append(MessageState(id: nextID(), role: .user,
                blocks: (files.isEmpty ? [] : [.files(files)]) + [.markdown(text)], time: Date()))
            let answer = nextID()
            store.transcript.messages.append(MessageState(id: answer, role: .assistant, blocks: [], time: Date(),
                                                          model: store.composer.model?.name, streaming: true))
            keep()
            stream(into: answer)
            return true
        }
        actions.stop = { [weak self] in
            guard let self else { return }
            typing?.cancel()
            if let last = store.transcript.messages.last, last.streaming {
                change(last.id) { $0.streaming = false; $0.blocks.append(.stopped) }
            }
            store.composer.streaming = false
            if let id = store.selection { chat(id) { $0.mark = .none } }
        }
        actions.stopAndSend = { [weak self] text in
            guard let self else { return false }
            store.actions.stop()
            return store.actions.send(text)
        }
        actions.cancelWaiting = { [weak self] id in self?.store.composer.waiting.removeAll { $0.id == id } }
        actions.editWaiting = { [weak self] id in
            guard let self, let item = store.composer.waiting.first(where: { $0.id == id }) else { return }
            store.composer.waiting.removeAll { $0.id == id }
            store.drafts.putBack(item.text, to: store.selection)
        }
        actions.retry = { [weak self] message in
            self?.change(message) { $0.blocks = []; $0.streaming = true }
            self?.stream(into: message)
        }
        actions.edit = { [weak self] message, text in
            self?.change(message) { $0.blocks = [.markdown(text)]; $0.branch = BranchState(index: 2, count: 2) }
            return true
        }
        actions.showBranch = { [weak self] message, step in
            self?.change(message) { m in
                if let b = m.branch { m.branch = BranchState(index: min(max(b.index + step, 1), b.count), count: b.count) }
            }
        }
        actions.answer = { [weak self] ask, action, _ in
            guard let self else { return }
            for message in store.transcript.messages {
                change(message.id) { m in
                    m.blocks = m.blocks.map { block -> BlockState in
                        switch block {
                        case .approval(var a) where a.id == ask:
                            a.status = .answered(a.actions.first { $0.id == action }?.label ?? action)
                            return .approval(a)
                        case .question(var q) where q.id == ask:
                            q.status = .answered(q.actions.first { $0.id == action }?.label ?? action)
                            return .question(q)
                        default: return block
                        }
                    }
                }
            }
            if let id = store.selection { chat(id) { $0.mark = .none } }
        }
        actions.railAnswer = { [weak self] id in
            let messages = self?.store.transcript.messages ?? []
            guard let at = messages.firstIndex(where: { $0.id == id }), at + 1 < messages.count else { return "" }
            return MessageRail.preview(messages[at + 1].text)
        }
        actions.selectModel = { [weak self] id in
            self?.store.composer.modelID = id
            if let efforts = self?.store.composer.model?.efforts, let effort = self?.store.composer.effort, !efforts.contains(effort) {
                self?.store.composer.effort = efforts.first
            }
        }
        actions.selectEffort = { [weak self] in self?.store.composer.effort = $0 }
        actions.toggleConnector = { [weak self] id in
            guard let self, let i = store.composer.connectors.firstIndex(where: { $0.id == id }) else { return }
            store.composer.connectors[i].on.toggle()
        }
        actions.attach = { [weak self] urls in
            for url in urls {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                self?.store.composer.attachments.append(AttachmentState(id: UUID().uuidString, name: url.lastPathComponent,
                    detail: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
            }
        }
        actions.attachData = { [weak self] data, name in
            self?.store.composer.attachments.append(AttachmentState(id: UUID().uuidString, name: name,
                detail: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file), thumbnail: data))
        }
        actions.removeAttachment = { [weak self] id in self?.store.composer.attachments.removeAll { $0.id == id } }
        actions.openLink = { NSWorkspace.shared.open($0) }
        actions.openSystemNotifications = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
        actions.submitServer = { [weak self] address in self?.store.phase = .signingIn(server: address) }
        actions.cancelSignIn = { [weak self] in self?.store.phase = .signedIn }
        actions.cancelSetup = { [weak self] in self?.store.phase = .setup(SetupState()) }
        actions.trustCertificate = { [weak self] in self?.store.phase = .signedIn }
        actions.changeServer = { [weak self] in self?.store.phase = .setup(SetupState(address: Samples.account.server)) }
        actions.signOut = { [weak self] in self?.store.phase = .setup(SetupState(address: Samples.account.server)) }
        actions.attachToSession = { [weak self] urls, ref in self?.attach(urls, temporary: false, to: ref) }
        actions.signInAgain = { [weak self] in self?.store.agents = SampleAgents.agents }
        actions.setStartAtLogin = { [weak self] on in self?.store.loginItem = on ? .on : .off }
        store.actions = actions
    }
}
#endif
