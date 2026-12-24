#if os(macOS) || os(Linux)
import Foundation

/// A file the user added, on its way to the server.
@MainActor
final class PendingFile {
    let id = UUID().uuidString
    let name: String
    let type: String
    let file: URL
    /// Made by the app (a pasted picture) and removed with it.
    let temporary: Bool
    let size: Int
    var uploadID: String?
    var sent = 0
    var ready = false
    var cancelled = false
    var failed: LiveProblem?
    var thumbnail: Data?
    var task: Task<Void, Never>?

    init(file: URL, name: String, type: String, size: Int, temporary: Bool) {
        self.file = file; self.name = name; self.type = type; self.size = size; self.temporary = temporary
    }
}

extension Account {
    // MARK: What the composer holds

    var openChat: Chat? { openID.flatMap { chats[$0] } }

    var attachments: [PendingFile] {
        get { openChat?.attachments ?? draftAttachments }
        set { if let chat = openChat { chat.attachments = newValue } else { draftAttachments = newValue } }
    }

    var defaultModel: String? {
        let known = Set(models.map(\.id) + customModels.map { "custom:" + $0.id })
        if let chosen = draftModel, models.isEmpty || known.contains(chosen) { return chosen }
        return settings?.defaultModelId ?? models.first { $0.isDefault == true }?.id ?? models.first?.id
    }

    var modelID: String? { openChat?.conversation?.model ?? (openChat.map { $0.isNew } ?? true ? defaultModel : nil) }

    func efforts(of model: String?) -> [String] {
        guard let model else { return [] }
        let base = customModels.first { "custom:" + $0.id == model }?.baseModelId ?? model
        return models.first { $0.id == base }?.abilities?.reasoningEfforts ?? []
    }

    var effort: String? {
        let chosen = openChat?.conversation?.reasoningEffort ?? (openChat?.conversation == nil ? draftEffort : nil)
            ?? modelID.flatMap { settings?.reasoningEfforts?[$0] }
        return chosen.flatMap { efforts(of: modelID).contains($0) ? $0 : nil }
    }

    func selectModel(_ id: String) {
        guard let chat = openChat, !chat.isNew else {
            draftModel = id
            engine.env.preferences.set(id, forKey: ChatEngine.Key.model)
            return changed()
        }
        var patch = ConversationPatch()
        patch.setModel(id)
        change(chat, patch, what: .model) { $0.model = id }
    }

    func selectEffort(_ level: String) {
        guard let chat = openChat, !chat.isNew else { draftEffort = level; return changed() }
        var patch = ConversationPatch()
        patch.setReasoningEffort(level)
        change(chat, patch, what: .model) { $0.reasoningEffort = level }
    }

    private func change(_ chat: Chat, _ patch: ConversationPatch, what: LiveNotice.What, shown: (inout Conversation) -> Void) {
        let before = chat.conversation
        if var next = chat.conversation { shown(&next); chat.conversation = next }
        changed()
        let previous = chat.changing
        chat.changes += 1
        let number = chat.changes
        chat.changing = Task { [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            var done = false
            switch await attempt({ try await self.client.change(conversation: chat.id, patch) }) {
            case .success(let conversation): chat.conversation = conversation; done = true
            case .failure(let error):
                chat.conversation = before
                engine.show(what, engine.problem(error))
            case nil: return false
            }
            // A later change waits on this one, so only the last clears it.
            if chat.changes == number { chat.changing = nil }
            changed()
            return done
        }
    }

    func toggleConnector(_ id: String) {
        guard let i = connectors.firstIndex(where: { $0.id == id }), connectors[i].locked != true else { return }
        setConnector(id, !connectors[i].enabled)
    }

    private func setConnector(_ id: String, _ on: Bool) {
        guard let i = connectors.firstIndex(where: { $0.id == id }) else { return }
        let before = connectors[i].enabled
        connectors[i].enabled = on
        changed()
        func revert() { if let i = connectors.firstIndex(where: { $0.id == id }) { connectors[i].enabled = before } }
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.setConnector(id, enabled: on) }) {
            case .success(let connector):
                if let i = connectors.firstIndex(where: { $0.id == id }) { connectors[i] = connector }
            case .failure(let error):
                revert()
                // A computer's connector asks for a recent sign-in first.
                if case .reauthRequired(let renewal)? = error as? SignInError {
                    engine.renew(renewal) { [weak self] in self?.engine.account?.setConnector(id, on) }
                } else {
                    engine.show(.connector, engine.problem(error))
                }
            case nil: return
            }
            changed()
        }
    }

    // MARK: Attachments

    func attach(_ files: [(url: URL, type: String)], temporary: Bool = false) {
        for (url, type) in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
            let attachment = PendingFile(file: url, name: url.lastPathComponent, type: type, size: size ?? 0, temporary: temporary)
            if type.hasPrefix("image/"), let size, size <= 4 << 20 { attachment.thumbnail = try? Data(contentsOf: url) }
            if size == nil { attachment.failed = .other }
            else if let size, let limit = me?.limits?.maxAttachmentBytes, size > limit { attachment.failed = .tooLarge }
            attachments.append(attachment)
            if attachment.failed == nil { upload(attachment) }
        }
        changed()
    }

    private func upload(_ attachment: PendingFile) {
        let client = client, pacing = pacing
        attachment.task = Task { [weak self] in
            let created: @Sendable (String) -> Void = { id in
                Task { @MainActor in
                    attachment.uploadID = id
                    if attachment.cancelled { try? await client.cancelUpload(id) }
                }
            }
            let progress: @Sendable (Int, Int) -> Void = { sent, _ in
                Task { @MainActor in
                    guard sent > attachment.sent else { return }
                    attachment.sent = sent
                    self?.changed()
                }
            }
            do {
                var upload = try await client.upload(file: attachment.file, name: attachment.name, type: attachment.type,
                                                     pacing: pacing, created: created, progress: progress)
                // A document is read on the server before it can be sent.
                var waits = 0
                while upload.state.known == .processing || upload.state.known == .uploading {
                    guard waits < 600 else { throw APIError(status: 0, code: Open(.unavailable)) }
                    try await pacing.sleep(min(0.2 * Double(waits + 1), 1))
                    upload = try await client.upload(upload.id)
                    waits += 1
                }
                guard let self, !closed, !Task.isCancelled else { return }
                attachment.uploadID = upload.id
                if upload.state.known == .ready { attachment.ready = true }
                else { attachment.failed = upload.error.map { .server($0.detail) } ?? .other }
                changed()
            } catch {
                guard let self, !closed, !Task.isCancelled else { return }
                attachment.failed = engine.problem(error)
                changed()
            }
        }
    }

    func removeAttachment(_ id: String) {
        guard let found = attachments.first(where: { $0.id == id }) else { return }
        attachments.removeAll { $0.id == id }
        found.cancelled = true
        found.task?.cancel()
        discard(found)
        if let upload = found.uploadID {
            Task { [client] in try? await client.cancelUpload(upload) }
        }
        changed()
    }

    func discard(_ attachment: PendingFile) {
        if attachment.temporary { try? FileManager.default.removeItem(at: attachment.file) }
    }

    // MARK: Sending

    var streaming: Bool {
        guard let chat = openChat else { return false }
        return chat.unfinished != nil || chat.pending.values.contains { $0.problem == nil }
    }

    /// False when nothing was taken: the app keeps what was typed.
    @discardableResult
    func send(_ text: String) -> Bool {
        let held = attachments
        guard !streaming, held.allSatisfy(\.ready), !text.isEmpty || !held.isEmpty else { return false }
        let chat: Chat
        if let open = openChat {
            // What it would follow is not known yet.
            guard open.loaded else { return false }
            chat = open
            chat.attachments = []
        } else {
            draftAttachments = []
            chat = Chat(id: "new-" + UUID().uuidString, isNew: true)
            chat.loaded = true
            chat.newTitle = String(text.prefix(60))
            chats[chat.id] = chat
            openID = chat.id
        }
        chat.moves += 1
        let message = OutgoingMessage(conversationID: chat.id, text: text, parentID: chat.path.last?.id,
                                      uploadIDs: held.compactMap(\.uploadID))
        let files = held.map {
            MessageFile(fileId: nil, versionId: nil, name: $0.name, mime: $0.type, size: $0.size, available: nil,
                        withheld: nil, pages: nil, durationSeconds: nil, extractionError: nil)
        }
        held.forEach(discard)
        add(PendingSend(message: message, files: files), to: chat)
        return true
    }

    private func add(_ send: PendingSend, to chat: Chat) {
        var send = send
        if send.order == 0 { sends += 1; send.order = sends }
        chat.pending[send.message.replyID] = send
        deliver(chat, send.message.replyID)
    }

    /// False when it was not taken, so the editor keeps the words.
    @discardableResult
    func edit(_ target: String, _ text: String) -> Bool {
        guard let chat = openChat, !text.allSatisfy(\.isWhitespace) else { return false }
        // One that did not get through is sent with the new words; one on its way is not touched.
        if let (reply, send) = chat.pending.first(where: { $0.value.message.messageID == target }) {
            guard send.problem != nil, send.task == nil, !streaming else { return false }
            resend(chat, reply, text: text)
            return true
        }
        guard !streaming, let original = chat.tree[target], original.role.known == .user else { return false }
        chat.moves += 1
        add(PendingSend(message: edition(of: original, text, in: chat), files: original.files), to: chat)
        return true
    }

    /// A message written again as a new branch, with its files.
    private func edition(of original: Message, _ text: String, in chat: Chat) -> OutgoingMessage {
        var message = OutgoingMessage(conversationID: chat.id, text: text, parentID: original.parentId, mode: .edit,
                                      targetID: original.id)
        message.files = original.files.compactMap { file in
            guard let id = file.fileId, let version = file.versionId else { return nil }
            return .init(fileID: id, versionID: version)
        }
        return message
    }

    /// Asks a reply again, or sends again what was not sent.
    func retry(_ id: String) {
        guard let chat = openChat, !streaming else { return }
        if let (reply, send) = chat.pending.first(where: { $0.key == id || $0.value.message.messageID == id }) {
            guard send.problem != nil, send.task == nil else { return }
            return resend(chat, reply, text: nil)
        }
        guard let original = chat.tree[id], original.role.known == .assistant else { return }
        let message = OutgoingMessage(conversationID: chat.id, text: "", parentID: original.parentId, mode: .retry,
                                      targetID: id)
        chat.moves += 1
        add(PendingSend(message: message), to: chat)
    }

    /// Sends again what did not get through, with new words when `text` is given. Where the server
    /// may have the earlier try, the chat is read first.
    private func resend(_ chat: Chat, _ reply: String, text: String?) {
        guard let send = chat.pending[reply] else { return }
        chat.moves += 1
        chat.pending[reply]?.task = Task { [weak self] in
            guard let self else { return }
            var read = Read.done
            if send.uncertain, !chat.isNew {
                repeat { read = await self.read(chat) } while read == .stale && !closed
            }
            guard !closed, !Task.isCancelled, read != .gone else { return }
            guard var now = chat.pending[reply] else {
                // The server has it. New words go on top of it.
                if let text, let original = chat.tree[send.message.messageID] {
                    add(PendingSend(message: edition(of: original, text, in: chat), files: original.files), to: chat)
                }
                return changed()
            }
            now.task = nil
            var message = now.message
            if let text {
                message.text = text
                // Words that changed are another message.
                if now.uncertain { now.earlier = now.earlier ?? message.messageID }
                now.newIDs = true
            }
            if read == .failed {
                // Not known whether the earlier try arrived: the words wait, under their own ids.
                if text != nil {
                    chat.pending[reply] = nil
                    let kept = renumbered(now, message)
                    chat.pending[kept.message.replyID] = kept
                }
                return changed()
            }
            if let earlier = now.earlier, let held = chat.tree[earlier] {
                message = edition(of: held, message.text, in: chat)
                now.files = held.files
                now.newIDs = false
            } else if message.mode == .send, message.parentID != chat.path.last?.id {
                // What it follows is the last the server has now.
                message.parentID = chat.path.last?.id
                now.newIDs = true
            }
            chat.pending[reply] = nil
            add(renumbered(now, message), to: chat)
        }
        changed()
    }

    /// The send with `message`, under new ids when the old ones can't be used again.
    private func renumbered(_ send: PendingSend, _ message: OutgoingMessage) -> PendingSend {
        var send = send, message = message
        if send.newIDs, message.replyID == send.message.replyID {
            message.messageID = Self.newID()
            message.replyID = Self.newID()
        }
        send.newIDs = false
        send.message = message
        return send
    }

    static func newID() -> String { UUID().uuidString.lowercased() }

    /// The message as it will look, before the server has it.
    private func show(_ send: PendingSend, in chat: Chat) {
        let message = send.message
        var parent = message.parentID
        // A time, or it would sort before the branches it follows.
        let now = ISO8601DateFormatter()
        now.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let at = now.string(from: Date())
        if message.mode != .retry {
            var user = Self.asShown(send)
            user.createdAt = at
            chat.tree.insert([user])
            parent = message.messageID
        }
        var reply = Message(id: message.replyID, parentId: parent, role: .assistant, status: .running)
        reply.createdAt = at
        chat.tree.insert([reply])
        chat.leaf = message.replyID
        chat.epoch += 1
    }

    static func asShown(_ send: PendingSend) -> Message {
        var user = Message(id: send.message.messageID, parentId: send.message.parentID, role: .user,
                           parts: [MessagePart(id: "p0", type: .text, text: send.message.text, complete: true)])
        user.files = send.files
        return user
    }

    private func deliver(_ chat: Chat, _ reply: String) {
        guard var send = chat.pending[reply] else { return }
        send.problem = nil
        send.stopRequested = false
        send.waiting = false
        send.before = chat.leaf
        show(send, in: chat)
        chat.pending[reply] = send
        chat.pending[reply]?.task = Task { [weak self] in
            guard let self else { return }
            if chat.isNew, let problem = await make(chat) { return fail(chat, reply, problem, uncertain: false) }
            // The model or effort the user just chose.
            if let changing = chat.changing, !(await changing.value) { return fail(chat, reply, .other, uncertain: false) }
            guard !closed, !Task.isCancelled, var message = chat.pending[reply]?.message else { return }
            message.conversationID = chat.id
            let sender = sender
            let outcome = await attempt {
                try await sender.send(message, waiting: { [weak self] in await self?.waitsForNetwork(chat, reply) })
            }
            switch outcome {
            case .success(let sent):
                let stop = chat.pending.removeValue(forKey: reply)?.stopRequested ?? false
                chat.epoch += 1
                if var held = chat.tree[sent.replyID], held.parts.isEmpty {
                    held.eventNumber = sent.eventNumber
                    chat.tree.insert([held])
                }
                if stop { self.stop(chat, sent.replyID) }
                follow(chat)
                refresh(chat)
                refreshList()
            case .failure(let error):
                let code = (error as? APIError)?.code.known
                if let code, [.send_mismatch, .id_in_use, .reply_running, .gone].contains(code) {
                    chat.pending[reply]?.newIDs = true
                }
                let problem = engine.problem(error)
                fail(chat, reply, problem, uncertain: Self.mayHaveArrived(error))
                if code == .message_not_found { refresh(chat) }
                return
            case nil: return
            }
            changed()
        }
        changed()
    }

    static func mayHaveArrived(_ error: any Error) -> Bool {
        if let error = error as? SignInError, case .unavailable = error { return true }
        if let error = error as? APIError { return error.status >= 500 || error.code == .bad_response }
        return false
    }

    /// The new chat on the server, with the choices made for it. Nil when it is made.
    private func make(_ chat: Chat) async -> LiveProblem? {
        guard let model = defaultModel else {
            engine.show(.model, .other)
            return .other
        }
        let key = chat.createKey
        chat.creating = true
        defer { chat.creating = false }
        var result = await attempt({ try await self.client.createConversation(model: model, idempotencyKey: key) })
        // Deleted, and the answer was lost: the same key finds it.
        if chat.deleted, case .failure(let error) = result, Self.mayHaveArrived(error) {
            result = await attempt({ try await self.client.createConversation(model: model, idempotencyKey: key) })
        }
        switch result {
        case .success(var conversation):
            if chat.deleted {
                if case .failure(let error) = await attempt({ try await self.client.delete(conversation: conversation.id) }) {
                    engine.show(.delete, engine.problem(error))
                }
                refreshList()
                return .gone
            }
            if let level = draftEffort, efforts(of: model).contains(level) {
                var patch = ConversationPatch()
                patch.setReasoningEffort(level)
                if case .success(let changed) = await attempt({ try await self.client.change(conversation: conversation.id, patch) }) {
                    conversation = changed
                }
            }
            if let title = chat.renamedTo,
               case .success(let renamed) = await attempt({ try await self.client.rename(conversation: conversation.id, title: title) }) {
                conversation = renamed
            }
            guard !closed else { return .other }
            let old = chat.id
            chat.id = conversation.id
            chat.isNew = false
            chat.conversation = conversation
            chats[old] = nil
            chats[chat.id] = chat
            if openID == old { openID = chat.id }
            engine.env.chatMade(old, chat.id)
            // Deleted while the choices were being set.
            if chat.deleted { delete(chat.id); return .gone }
            return nil
        case .failure(let error):
            return engine.problem(error)
        case nil: return .other
        }
    }

    private func fail(_ chat: Chat, _ reply: String, _ problem: LiveProblem, uncertain: Bool) {
        guard !closed, !chat.deleted, var send = chat.pending[reply] else { return }
        chat.epoch += 1
        chat.tree.remove(send.message.mode == .retry ? reply : send.message.messageID)
        chat.leaf = send.before.flatMap { chat.tree[$0] == nil ? nil : $0 }
        if send.message.mode == .retry {
            // Nothing of the user's to keep.
            chat.pending[reply] = nil
            engine.show(.answer, problem)
        } else {
            send.problem = problem
            send.uncertain = send.uncertain || uncertain
            send.task = nil
            send.waiting = false
            chat.pending[reply] = send
        }
        if problem == .replyRunning { refresh(chat) }
        changed()
    }

    // MARK: Stopping

    /// How long a Stop waits for the answer to a send before giving it up.
    private static let stopWait: TimeInterval = 5

    func stopReply() {
        guard let chat = openChat else { return }
        var asked = false
        for (reply, send) in chat.pending where send.problem == nil {
            chat.pending[reply]?.stopRequested = true
            asked = true
            if send.waiting || !engine.networkUp || !engine.reached {
                abandon(chat, reply)
            } else {
                let sleep = pacing.sleep
                Task { [weak self] in
                    try? await sleep(Self.stopWait)
                    if chat.pending[reply]?.stopRequested == true { self?.abandon(chat, reply) }
                }
            }
        }
        if !asked, let reply = chat.unfinished { stop(chat, reply.id) }
        changed()
    }

    private func waitsForNetwork(_ chat: Chat, _ reply: String) {
        chat.pending[reply]?.waiting = true
        if chat.pending[reply]?.stopRequested == true { abandon(chat, reply) }
    }

    /// A stopped send that the network holds is "not sent". Should the server have taken it, it
    /// is told to stop.
    private func abandon(_ chat: Chat, _ reply: String) {
        guard !closed, let send = chat.pending[reply], send.problem == nil else { return }
        send.task?.cancel()
        fail(chat, reply, .offline, uncertain: true)
        guard !chat.isNew else { return }
        Task { [client] in try? await client.stopReply(conversation: chat.id, message: reply) }
    }

    private func stop(_ chat: Chat, _ message: String) {
        // Only what has been shown is kept.
        let seen = chat.tree[message]?.eventNumber
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.stopReply(conversation: chat.id, message: message, lastEvent: seen) }) {
            case .success:
                // The follower hears the end; without one, the chat is read again.
                if chat.followers[message] == nil { refresh(chat) }
            case .failure(let error): engine.show(.stop, engine.problem(error))
            case nil: return
            }
        }
    }

    /// What was written and has not arrived, oldest first. Nil id: the new chat.
    func unsentTexts() -> [UnsentText] {
        chats.values.flatMap { chat in chat.pending.values.map { (chat, $0) } }
            .filter { $0.1.message.mode != .retry && !$0.1.message.text.isEmpty }
            .sorted { $0.1.order < $1.1.order }
            .map { UnsentText(chatID: $0.0.isNew ? nil : $0.0.id, text: $0.1.message.text) }
    }

    // MARK: Approvals

    func answer(_ id: String, _ action: String, _ values: [String: [String]]) {
        guard let ask = approvals.first(where: { $0.id == id }), !answering.contains(id), let index = Int(action),
              let answer = TranscriptBuilder.answer(ask, action: index, values: values) else { return }
        if ask.kind.known == .link, answer.action == "accept", let url = ask.url.flatMap(URL.init(string:)),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            engine.env.openBrowser(url)
        }
        answering.insert(id)
        changed()
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({
                try await self.client.answer(approval: id, conversation: ask.conversationId, action: answer.action, content: answer.content)
            }) {
            case .success:
                approvals.removeAll { $0.id == id }
                answered[id] = ask
                answers[id] = answer.action != "accept" ? (answer.action == "decline" ? .denied : .cancelled)
                    : ask.kind.known == .tool || ask.kind.known == .browser ? .allowed : .answered
            case .failure(let error):
                let problem = engine.problem(error)
                if problem == .alreadyAnswered || problem == .gone {
                    closedAsks.insert(id)
                    approvals.removeAll { $0.id == id }
                }
                engine.show(.answer, problem)
            case nil: return
            }
            answering.remove(id)
            if let chat = chats[ask.conversationId] { refresh(chat) }
            refreshApprovals()
            changed()
        }
        // Sign-in renewal is not asked by this route.
    }

    // MARK: Rename, move, delete

    func rename(_ id: String, _ title: String) {
        guard chats[id]?.isNew != true else {
            // Given to the server once the chat is there.
            chats[id]?.newTitle = title
            chats[id]?.renamedTo = title
            return changed()
        }
        edit(row: id, what: .rename, show: { $0.title = title; $0.titleByUser = true }) {
            try await self.client.rename(conversation: id, title: title)
        }
    }

    func move(_ id: String, _ project: String?) {
        guard chats[id]?.isNew != true else { return }
        edit(row: id, what: .move, show: { $0.projectId = project }) {
            try await self.client.move(conversation: id, toProject: project)
        }
    }

    private func edit(row id: String, what: LiveNotice.What, show: (inout ConversationSummary) -> Void,
                      call: @escaping () async throws -> Conversation) {
        let before = rows.first { $0.id == id }
        if let i = rows.firstIndex(where: { $0.id == id }) { show(&rows[i]) }
        if let i = searchResults?.firstIndex(where: { $0.id == id }) { show(&searchResults![i]) }
        changed()
        Task { [weak self] in
            guard let self else { return }
            switch await attempt(call) {
            case .success(let conversation):
                chats[id]?.conversation = conversation
                refreshList()
            case .failure(let error):
                if let before, let i = rows.firstIndex(where: { $0.id == id }) { rows[i] = before }
                engine.show(what, engine.problem(error))
            case nil: return
            }
            changed()
        }
    }

    func delete(_ id: String) {
        let chat = chats[id]
        let before = rows
        if openID == id { openID = nil }
        rows.removeAll { $0.id == id }
        searchResults?.removeAll { $0.id == id }
        if let chat, chat.isNew {
            chat.deleted = true
            chats[id] = nil
            // A chat being created is left to finish, and then deleted on the server.
            if !chat.creating { chat.cancel() }
            return changed()
        }
        chat?.stopFollowing()
        changed()
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.delete(conversation: id) }) {
            case .success:
                chats.removeValue(forKey: id)?.cancel()
                refreshList()
            case .failure(let error):
                let problem = engine.problem(error)
                if problem != .gone {
                    if !rows.contains(where: { $0.id == id }), let row = before.first(where: { $0.id == id }) { rows.insert(row, at: 0) }
                    engine.show(.delete, problem)
                    refreshList()
                }
            case nil: return
            }
            changed()
        }
    }
}
#endif
