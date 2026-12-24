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
        for approval in feed.approvals { waiting.insert(approval.conversationId) }
        for reply in feed.replies {
            if reply.state.known == .awaiting_input { waiting.insert(reply.conversationId) }
            else { live.insert(reply.conversationId) }
        }
        // The chat on screen knows sooner than the feed.
        if let chat = openChat, streaming { live.insert(chat.id) }
        func row(_ summary: ConversationSummary) -> LiveChatRow {
            LiveChatRow(id: summary.id, title: summary.title, projectID: summary.projectId, updated: summary.lastActivity,
                        mark: waiting.contains(summary.id) ? .waiting : live.contains(summary.id) ? .live : .none)
        }
        var out = LiveSidebar()
        out.phase = listPhase
        out.hasMore = hasMore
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
        return out
    }

    private func transcript(_ chat: Chat) -> LiveTranscript {
        var out = LiveTranscript()
        out.chatID = chat.id
        if !chat.loaded, chat.tree.count == 0 {
            out.phase = chat.failed ? .failed : .loading
            return out
        }
        var builder = TranscriptBuilder()
        builder.conversationID = chat.id
        builder.cache = chat.built
        builder.replying = streaming
        builder.modelNames = Dictionary((models.map { ($0.id, $0.name) } + customModels.map { ("custom:" + $0.id, $0.name) }),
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
        out.messages = builder.messages(tree: chat.tree, path: path + unsent.map(Account.asShown))
        out.hasEarlier = chat.cursor != nil && !(chat.leaf.map { chat.tree.path(to: $0).complete } ?? true)
        out.loadingEarlier = chat.loadingEarlier
        out.earlierFailed = chat.earlierFailed
        fetchThumbnails(out.messages)
        return out
    }

    private func composer() -> LiveComposer {
        var out = LiveComposer()
        out.models = models.filter { $0.unlisted != true || $0.id == modelID }.map {
            LiveModel(id: $0.id, name: $0.name, detail: $0.description ?? "", efforts: $0.abilities?.reasoningEfforts ?? [])
        } + customModels.map {
            LiveModel(id: "custom:" + $0.id, name: $0.name, detail: $0.description ?? "", efforts: efforts(of: "custom:" + $0.id))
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
        return out
    }
}
#endif
