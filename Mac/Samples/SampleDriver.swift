#if DEBUG
import AppKit
import CereaCore
import Foundation

/// Answers the screens' actions with sample data, so the app can be used without a server.
@MainActor
final class SampleDriver {
    private let store: MacStore
    private var transcripts: [String: TranscriptState] = [:]
    private var typing: Task<Void, Never>?
    private var serial = 0

    init(store: MacStore) {
        self.store = store
        reset()
        connect()
    }

    func reset() {
        typing?.cancel()
        transcripts = [:]
        store.phase = .signedIn
        store.connection = .online
        store.account = Samples.account
        store.sidebar = SidebarState(projects: Samples.projects, chats: Samples.chats)
        store.starters = Samples.starters
        store.composer = Samples.composer
        store.notifications = NotificationSettings()
        store.selection = nil
        store.transcript = TranscriptState()
        store.drafts = Drafts()
        store.search = ""
        store.renaming = nil
        store.editing = nil
        store.answers = [:]
        store.openProjects = []
        store.hint = nil
        store.columns = .automatic
        store.hovered = nil
        store.dropTargeted = false
        store.settingsTab = .general
        store.confirmingDelete = nil
    }

    private func nextID() -> String { serial += 1; return "new-\(serial)" }

    private func show(_ id: String?) {
        guard let id else { store.transcript = TranscriptState(); store.composer.streaming = false; return }
        var shown = transcripts[id] ?? Samples.transcript(id)
        shown.chat = id
        store.transcript = shown
        store.composer.streaming = store.transcript.messages.last?.streaming == true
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

    private func connect() {
        var actions = MacActions()
        actions.open = { [weak self] in self?.show($0) }
        actions.rename = { [weak self] id, title in self?.chat(id) { $0.title = title } }
        actions.move = { [weak self] id, project in self?.chat(id) { $0.projectID = project } }
        actions.delete = { [weak self] id in
            guard let self else { return }
            store.sidebar.chats.removeAll { $0.id == id }
            store.drafts.remove(id)
            if store.selection == id { store.select(nil) }
        }
        actions.reload = { [weak self] in
            self?.store.connection = .online
            self?.store.sidebar.phase = .loaded
        }
        actions.loadEarlier = { [weak self] in self?.store.transcript.hasEarlier = false }
        actions.send = { [weak self] text in
            guard let self else { return false }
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
        store.actions = actions
    }
}
#endif
