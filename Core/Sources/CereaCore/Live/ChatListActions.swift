#if os(macOS) || os(Linux)
import Foundation

/// What can be done to several chats at once, or to one from a list.
public enum ChatAction: Equatable, Sendable {
    case archive, unarchive, delete
    /// To a project, or out of one.
    case move(String?)
}

extension ChatEngine {
    /// Opens the chat on the branch that holds `message`. False when it cannot be shown.
    public func reveal(_ message: String, in conversation: String) async -> Bool {
        await account?.reveal(message, in: conversation) ?? false
    }

    /// Writes the chat's title again.
    public func regenerateTitle(_ id: String) { account?.regenerateTitle(id) }

    /// One request per chat, a few at a time. Returns the ids it failed for.
    /// `sessions`: with `.delete`, what becomes of the sessions the chats started.
    @discardableResult
    public func act(_ action: ChatAction, on ids: [String], sessions: SessionsDecision = .nothing) async -> [String] {
        await account?.act(action, on: ids, sessions: sessions) ?? ids
    }
}

extension Account {
    func regenerateTitle(_ id: String) {
        guard chats[id]?.isNew != true else { return }
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.regenerateTitle(conversation: id) }) {
            case .success(let title):
                if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].title = title }
                if let i = searchResults?.firstIndex(where: { $0.id == id }) { searchResults?[i].title = title }
                chats[id]?.conversation?.title = title
                chatsChanged()
            case .failure(let error): engine.show(.retitle, engine.problem(error))
            case nil: return
            }
            changed()
        }
    }

    /// The lists outside the sidebar are read again.
    func chatsChanged() {
        pages.chatsRevision += 1
        refreshList()
        changed()
    }

    func act(_ action: ChatAction, on ids: [String], sessions: SessionsDecision) async -> [String] {
        var seen = Set<String>()
        // A chat still being made is not on the server yet.
        let wanted = ids.filter { seen.insert($0).inserted && chats[$0]?.isNew != true }
        var failed: [String] = []
        var problem: LiveProblem?
        // Before asking: the feed may tell of a deletion before the answer does.
        if action == .delete {
            deletingHere.formUnion(wanted)
            engine.agents?.hide(sessions.going(chats: wanted))
        }
        /// Those a recent sign-in is wanted for.
        var lapsed: [String] = [], renewal: Reauthentication?
        var at = 0
        while at < wanted.count, !closed {
            let some = wanted[at..<min(at + 4, wanted.count)]
            at += some.count
            let answers = await withTaskGroup(of: (String, (any Error)?).self) { group in
                for id in some {
                    group.addTask { [client, agents = sessions.agents] in
                        do {
                            switch action {
                            case .archive: _ = try await client.setArchived(conversation: id, true)
                            case .unarchive: _ = try await client.setArchived(conversation: id, false)
                            case .delete: try await client.delete(conversation: id, agents: agents)
                            case .move(let project): _ = try await client.move(conversation: id, toProject: project)
                            }
                            return (id, nil)
                        } catch {
                            return (id, error)
                        }
                    }
                }
                var out: [(String, (any Error)?)] = []
                for await answer in group { out.append(answer) }
                return out
            }
            guard !closed else { return wanted }
            for (id, error) in answers {
                if action == .delete, case .reauthRequired(let wanted)? = error as? SignInError {
                    lapsed.append(id)
                    renewal = wanted
                    deletingHere.remove(id)
                } else
                // Deleting what is already gone has done what was asked.
                if let error, !(action == .delete && (error as? APIError)?.status == 404) {
                    failed.append(id)
                    deletingHere.remove(id)
                    problem = engine.problem(error)
                } else {
                    engine.succeeded()
                    applied(action, id)
                }
            }
            changed()
        }
        if let problem {
            let what: LiveNotice.What = switch action {
            case .archive, .unarchive: .archive
            case .delete: .delete
            case .move: .move
            }
            engine.show(what, problem)
        }
        if action == .delete {
            let kept = failed + lapsed, gone = wanted.filter { !kept.contains($0) }
            engine.agents?.settle(sessions.going(chats: kept), deleted: false)
            if !gone.isEmpty {
                engine.agents?.settle(sessions.going(chats: gone), deleted: true, unlisted: sessions.unlisted)
            }
        }
        engine.agents?.chatsChanged()
        chatsChanged()
        if let renewal {
            let signedIn = await withCheckedContinuation { waiting in
                engine.renew(renewal) { waiting.resume(returning: $0) }
            }
            if signedIn, let account = engine.account {
                failed += await account.act(.delete, on: lapsed, sessions: sessions)
            } else {
                failed += lapsed
            }
        }
        return wanted.filter(failed.contains)
    }

    /// The list shows it at once; the server's list follows.
    private func applied(_ action: ChatAction, _ id: String) {
        switch action {
        case .delete:
            rows.removeAll { $0.id == id }
            searchResults?.removeAll { $0.id == id }
            chats.removeValue(forKey: id)?.cancel()
            if openID == id { openID = nil }
        case .archive:
            rows.removeAll { $0.id == id }
            searchResults?.removeAll { $0.id == id }
            chats[id]?.newTitle = ""
            chats[id]?.conversation?.projectId = nil
            // The open chat is still shown, and says that it is archived.
            chats[id]?.conversation?.archivedAt = Date().ISO8601Format()
        case .unarchive:
            chats[id]?.conversation?.archivedAt = nil
        case .move(let project):
            if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].projectId = project }
            if let i = searchResults?.firstIndex(where: { $0.id == id }) { searchResults?[i].projectId = project }
            chats[id]?.conversation?.projectId = project
        }
    }


    func reveal(_ message: String, in id: String) async -> Bool {
        guard openID == id, let chat = chats[id] else { return false }
        if !chat.loaded { await read(chat) }
        // The next older page first: a branch read on its own could leave a gap below it.
        if chat.tree[message] == nil, chat.cursor != nil { _ = await earlierPage(of: chat)?.value }
        if chat.tree[message] == nil {
            // On a branch or a page not read yet.
            guard case .success(let page)? = await attempt({
                try await self.client.messages(conversation: id, leaf: message, limit: 100)
            }) else { return false }
            chat.tree.insert(page.items)
        }
        guard openID == id, chats[id] === chat, chat.tree[message] != nil else { return false }
        // The branch on screen is left only when the message is not on it.
        if !chat.path.contains(where: { $0.id == message }) {
            chat.stopFollowing()
            chat.moves += 1
            chat.leaf = chat.tree.newestLeaf(under: message)
            follow(chat)
        }
        changed()
        return true
    }

    /// Reading a chat marks it read on the server: its dot goes at once.
    func markedRead(_ id: String) {
        if let i = rows.firstIndex(where: { $0.id == id }), rows[i].unread == true { rows[i].unread = false }
    }
}
#endif
