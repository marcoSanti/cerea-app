#if os(macOS) || os(Linux)
import Foundation

extension Account {
    func fill(_ out: inout LiveState) {
        out.sidebar = sidebar()
        out.openID = openID
        if let chat = openChat { out.transcript = transcript(chat) }
        out.composer = composer()
    }

    private func sidebar() -> LiveSidebar {
        var waiting = Set(approvals.map(\.conversationId))
        var live: Set<String> = []
        for approval in feed.approvals where answered[approval.id] == nil && !closedAsks.contains(approval.id) {
            waiting.insert(approval.conversationId)
        }
        // A reply can be `awaiting_input` for days after its question expired: only an open ask,
        // which the "Needs You" list shows too, counts as waiting.
        for reply in feed.replies where reply.state.known != .awaiting_input { live.insert(reply.conversationId) }
        // The chat on screen knows sooner than the feed. A reply that only waits for an answer is not at work.
        if let chat = openChat, streaming,
           chat.unfinished?.status?.known != .awaiting_input || chat.pending.values.contains(where: { $0.problem == nil }) {
            live.insert(chat.id)
        }
        func row(_ summary: ConversationSummary) -> LiveChatRow {
            LiveChatRow(id: summary.id, title: summary.title, projectID: summary.projectId, updated: summary.lastActivity,
                        mark: waiting.contains(summary.id) ? .waiting : live.contains(summary.id) ? .live : .none,
                        unread: summary.unread == true && summary.id != openID, titleByUser: summary.titleByUser == true)
        }
        var out = LiveSidebar()
        out.phase = listPhase
        out.hasMore = hasMore
        out.moreFailed = moreFailed
        out.projects = projects.map { LiveProject(id: $0.id, name: $0.name) }
        let listed = Set(rows.map(\.id))
        // A chat being made, or made and not listed yet, is at the top.
        let own = chats.values.filter { !listed.contains($0.id) && !$0.newTitle.isEmpty }
            .sorted { $0.created > $1.created }
        out.chats = own.map {
            LiveChatRow(id: $0.id, title: $0.conversation?.title ?? $0.newTitle, projectID: nil, updated: $0.created,
                        mark: live.contains($0.id) ? .live : .none)
        } + rows.map(row)
        out.results = searchResults.map { $0.map(row) }
        out.waiting = waiting.count
        if let id = openID {
            out.open = out.chats.first { $0.id == id } ?? chats[id]?.conversation.map { chat in
                LiveChatRow(id: id, title: chat.title, projectID: chat.projectId, updated: chat.lastActivity,
                            mark: waiting.contains(id) ? .waiting : live.contains(id) ? .live : .none,
                            titleByUser: chat.titleByUser == true, archived: chat.archivedAt != nil)
            }
        }
        return out
    }

    func transcript(_ chat: Chat) -> LiveTranscript {
        var out = LiveTranscript()
        out.chatID = chat.id
        out.work = work(chat, helpers: 0)
        if !chat.loaded, chat.tree.count == 0 {
            out.phase = chat.failed ? .failed : .loading
            return out
        }
        var builder = TranscriptBuilder()
        builder.conversationID = chat.id
        builder.apps = true
        builder.cache = chat.built
        builder.wholes = chat.wholes
        let hasEarlier = chat.cursor != nil && !(chat.leaf.map { chat.tree.path(to: $0).complete } ?? true)
        builder.whole = !hasEarlier
        builder.replying = streaming
        builder.modelNames = Dictionary((models.map { ($0.id, $0.name) } + customModels.map { ($0.id, $0.name) }),
                                        uniquingKeysWith: { a, _ in a })
        builder.approvals = approvals.filter { $0.conversationId == chat.id }
        builder.answering = answering
        builder.answered = answered.values.filter { $0.conversationId == chat.id }.compactMap { ask in
            answers[ask.id].map { (ask, $0) }
        }.sorted { $0.0.id < $1.0.id }
        builder.drafts = chat.drafts
        let unsent = chat.unsent
        for send in unsent { builder.unsent[send.message.messageID] = send.problem }
        let thumbnails = thumbnails
        builder.thumbnail = { thumbnails[$0] }
        let path = chat.path
        // What did not get through is not in the tree: it is shown after what the server has.
        let built = builder.build(tree: chat.tree, path: path + unsent.map(Account.asShown))
        out.messages = built.messages
        out.items = built.items
        let helpers = built.messages.last?.blocks.filter {
            if case .subAgent(let agent) = $0 { return agent.phase == .working }
            return false
        }.count ?? 0
        out.work = work(chat, helpers: helpers)
        out.sessions = ChatStartedSession.collect(path, updates: chat.built.sessionUpdates)
        out.hasEarlier = hasEarlier
        out.rail = railTicks(chat, partial: out.hasEarlier, unsent: unsent.map(Account.asShown))
        out.items.elsewhere = ChatItems.identifiers(in: chat.tree.all, outside: Set(path.map(\.id)))
        out.items.countsByBranch = countsByBranch == true
        out.items.unread = chat.cursor != nil || !chat.loaded
        let unfinished = chat.tree.all.filter { $0.isUnfinished && chat.pending[$0.id]?.problem == nil }
        let sent = Set(chat.pending.filter { $0.value.problem == nil }.keys)
        out.items.writing = Set(unfinished.filter { !$0.isResting }.map(\.id))
            .union(sent).union(chat.wanted.map { [$0] } ?? [])
        out.items.resting = Set(unfinished.filter(\.isResting).map(\.id)).subtracting(sent)
        if !out.items.elsewhere.isEmpty { readCountsByBranch() }
        out.leaf = path.last?.id
        out.instructions = chat.conversation?.systemPrompt.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        out.projectName = chat.conversation?.projectName
        out.loadingEarlier = chat.loadingEarlier
        out.earlierFailed = chat.earlierFailed
        fetchThumbnails(out.messages)
        return out
    }

    /// What works or waits in this chat, counted as the sidebar's marks are.
    private func work(_ chat: Chat, helpers: Int) -> LiveChatWork {
        let asked = approvals.filter { $0.conversationId == chat.id }.map(\.id)
            + feed.approvals.filter { $0.conversationId == chat.id }.map(\.id)
        let asks = Set(asked.filter { answered[$0] == nil && !closedAsks.contains($0) })
        let open = openID == chat.id
        let replying = open && streaming
            && (chat.unfinished?.status?.known != .awaiting_input || chat.pending.values.contains { $0.problem == nil })
        // The chat on screen, once read and up to date, knows its own reply.
        let current = open && chat.loaded && !chat.stale && chat.reading == nil && chat.wanted == nil
        return LiveChatWork(feed: feed, chat: chat.id, asks: asks, replying: replying, current: current,
                            helpers: helpers)
    }

    private func composer() -> LiveComposer {
        var out = LiveComposer()
        // Until the conversation is read, the list says its model: the picker keeps its name.
        let modelID = self.modelID ?? openChat.flatMap { chat in
            (rows + (searchResults ?? [])).first { $0.id == chat.id }?.model
        }
        let catalogue = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        out.models = models.filter { $0.unlisted != true || $0.id == modelID }.map {
            LiveModel(id: $0.id, name: $0.name, detail: $0.description ?? "", efforts: $0.abilities?.reasoningEfforts ?? [],
                      // Only own-key models have ids of this form.
                      ownKey: $0.id.hasPrefix("my/"), images: $0.abilities?.images == true, tools: $0.abilities?.tools == true)
        } + customModels.map {
            let base = catalogue[$0.baseModelId]
            return LiveModel(id: $0.id, name: $0.name, detail: $0.description ?? "", efforts: efforts(of: $0.id),
                             base: base?.name ?? $0.baseModelId, images: base?.abilities?.images == true,
                             tools: base?.abilities?.tools == true)
        }
        out.modelID = modelID
        out.effort = effort
        out.connectors = connectors.map {
            LiveConnector(id: $0.id, name: $0.name, on: $0.enabled, needsSignIn: $0.status == "needs_sign_in", locked: $0.locked == true)
        }
        out.attachments = attachments.map {
            var live = LiveAttachment(id: $0.id, name: $0.name, size: $0.size)
            live.thumbnail = $0.thumbnail
            live.sent = $0.ready ? nil : $0.sent
            live.failed = $0.failed
            return live
        }
        out.streaming = streaming
        if let chat = openChat {
            out.waiting = waitingLines(chat)
            out.canQueue = queuesOnServer && streaming && chat.loaded
        }
        out.noModels = modelsRead && out.models.isEmpty
        // Of the conversation as read, not of the list's row.
        if modelsRead, !out.models.isEmpty, let modelID = self.modelID, let chat = openChat, !chat.isNew,
           !out.models.contains(where: { $0.id == modelID }) {
            if chat.modelSought == modelID { out.modelGone = true }
            else if chat.modelAsked != modelID {
                chat.modelAsked = modelID
                lookForModel(modelID, in: chat)
            }
        }
        // A reply of a model that is gone cannot be followed by another.
        if out.modelGone { out.canQueue = false }
        out.choices = choices()
        return out
    }
}
#endif
