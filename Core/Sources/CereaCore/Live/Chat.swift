#if os(macOS) || os(Linux)
import Foundation

/// One chat as held in memory.
@MainActor
final class Chat {
    var id: String
    /// Not made on the server yet.
    var isNew: Bool
    let createKey = UUID().uuidString
    var newTitle = ""
    let created = Date()

    var tree = MessageTree()
    /// What is built of it for the screen.
    let built = TranscriptCache()
    var conversation: Conversation?
    /// Older messages not read yet.
    var cursor: String?
    var loaded = false
    var failed = false
    /// Something changed while it was not shown.
    var stale = false
    /// The end of the branch shown.
    var leaf: String?
    /// A reply the feed says is being written, to be shown when it is read.
    var wanted: String?
    var refreshing = false
    var again = false
    var loadingEarlier = false
    var earlierFailed = false

    /// Sends not accepted yet, by reply id.
    var pending: [String: PendingSend] = [:]
    var followers: [String: Task<Void, Never>] = [:]
    /// What each followed reply is writing now, not logged yet.
    var drafts: [String: [ReplyDraft]] = [:]
    var attachments: [PendingFile] = []
    /// Raised by every change made here: a page asked for before it is out of date.
    var epoch = 0
    /// Raised when the user moves to another branch or sends.
    var moves = 0
    /// A change of model or effort on its way.
    var changing: Task<Bool, Never>?
    /// How many were asked for: only the last one clears `changing`.
    var changes = 0
    /// Deleted while it was being made: delete it on the server once it is there.
    var deleted = false
    /// A name the user gave before it existed.
    var renamedTo: String?
    var creating = false
    /// When it was last on screen, for letting old ones go.
    var used = 0

    init(id: String, isNew: Bool = false) {
        self.id = id
        self.isNew = isNew
    }

    func stopFollowing() {
        followers.values.forEach { $0.cancel() }
        followers = [:]
        drafts = [:]
    }

    func cancel() {
        stopFollowing()
        for send in pending.values { send.task?.cancel() }
        for attachment in attachments { attachment.task?.cancel() }
    }

    /// Sends that did not get through, in the order they were made.
    var unsent: [PendingSend] {
        pending.values.filter { $0.problem != nil }.sorted { $0.order < $1.order }
    }

    /// Nothing of the user's would be lost with it.
    var forgettable: Bool { !isNew && pending.isEmpty && attachments.isEmpty && followers.isEmpty && changing == nil }

    /// The branch shown, oldest first.
    var path: [Message] { (leaf ?? tree.defaultLeaf()).map { tree.path(to: $0).messages } ?? [] }

    /// The reply of the branch being written, or about to be.
    var unfinished: Message? { path.last { $0.role.known == .assistant && $0.isUnfinished } }
}

struct PendingSend {
    var message: OutgoingMessage
    var problem: LiveProblem?
    var stopRequested = false
    var task: Task<Void, Never>?
    var files: [MessageFile] = []
    var order = 0
    /// The answer never came: the server may have it.
    var uncertain = false
    /// The server holds these ids for something else.
    var newIDs = false
    /// An answer was lost and it waits for the network.
    var waiting = false
    /// An earlier attempt the server may have: if so, these new words edit it.
    var earlier: String?
    /// The end of the branch shown before this one was.
    var before: String?
}

enum Read { case done, stale, failed, gone }

extension Account {
    func open(_ id: String?) {
        guard id != openID else {
            if let chat = id.flatMap({ chats[$0] }), chat.failed { chat.failed = false; refresh(chat) }
            return
        }
        if let previous = openID.flatMap({ chats[$0] }) { previous.stopFollowing() }
        openID = id
        if let id {
            let chat = chats[id] ?? Chat(id: id)
            chats[id] = chat
            uses += 1
            chat.used = uses
            forgetOldChats()
            chat.failed = false
            chat.stale = false
            if !chat.isNew {
                follow(chat)
                refresh(chat)
            }
        }
        changed()
    }

    /// At most this many opened chats are kept.
    static let kept = 20

    private func forgetOldChats() {
        guard chats.count > Self.kept else { return }
        let old = chats.values.filter { $0.id != openID && $0.forgettable }.sorted { $0.used < $1.used }
        for chat in old.prefix(chats.count - Self.kept) { chats[chat.id] = nil }
    }

    /// Reads the chat again: the cached copy stays on screen meanwhile.
    func refresh(_ chat: Chat) {
        guard !closed, !chat.isNew else { return }
        // Reading marks it read: not while the user is elsewhere. A chat not shown yet is read.
        if chat.loaded, !engine.appActive { chat.stale = true; return }
        if chat.refreshing { chat.again = true; return }
        chat.refreshing = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                chat.again = false
                if await read(chat) == .stale { chat.again = true }
            } while chat.again && !closed
            chat.refreshing = false
        }
    }

    /// One read of the conversation and its newest messages.
    @discardableResult
    func read(_ chat: Chat) async -> Read {
        let id = chat.id, epoch = chat.epoch
        let result = await attempt {
            let conversation = try await self.client.conversation(id)
            let page = try await self.client.messages(conversation: id, limit: 100)
            return (conversation, page)
        }
        switch result {
        case .success(let (conversation, page)):
            // Something was sent or finished since: this page would undo it.
            guard chat.epoch == epoch else { return .stale }
            if chat.changing == nil { chat.conversation = conversation }
            apply(page, to: chat)
            chat.failed = false
            chat.stale = false
            if openID == chat.id { follow(chat) }
            changed()
            return .done
        case .failure(let error):
            let problem = engine.problem(error)
            if problem == .gone {
                chats.removeValue(forKey: chat.id)?.cancel()
                rows.removeAll { $0.id == chat.id }
                if openID == chat.id { openID = nil; engine.show(.chatDeleted, .gone) }
                refreshList()
                changed()
                return .gone
            }
            if !chat.loaded { chat.failed = true }
            changed()
            return .failed
        case nil: return .failed
        }
    }

    /// A page's messages, but not older than what is held of them.
    private func keepingNewer(_ page: [Message], in chat: Chat) -> [Message] {
        var messages = page
        // What a follower is reading is newer than what the list had.
        // So is what was shown of one that is followed no longer: a Stop and the next follower go on from there.
        for (i, message) in messages.enumerated() {
            guard let held = chat.tree[message.id], chat.followers[message.id] != nil
                    || (message.isUnfinished && held.eventNumber ?? 0 > message.eventNumber ?? 0) else { continue }
            messages[i].parts = held.parts
            messages[i].updates = held.updates
            messages[i].status = held.status
            messages[i].eventNumber = held.eventNumber
        }
        return messages
    }

    private func apply(_ page: Page<Message>, to chat: Chat) {
        var messages = keepingNewer(page.items, in: chat)
        // One being followed that this page does not have yet stays.
        for id in chat.followers.keys where !messages.contains(where: { $0.id == id }) {
            if let held = chat.tree[id] { messages.append(held) }
        }
        let listed = Set(messages.map(\.id))
        // The server has it, whatever became of the answer.
        chat.pending = chat.pending.filter { id, send in !(listed.contains(id) && send.problem != nil) }
        if page.nextCursor == nil {
            var tree = MessageTree(messages)
            // What is being sent is not listed yet.
            for (reply, send) in chat.pending where send.problem == nil {
                for id in [send.message.messageID, reply] where !listed.contains(id) {
                    if let held = chat.tree[id] { tree.insert([held]) }
                }
            }
            chat.tree = tree
            chat.cursor = nil
        } else {
            chat.tree.insert(messages)
            if !chat.loaded { chat.cursor = page.nextCursor }
        }
        // A leaf that was only here, and is not now.
        if let leaf = chat.leaf, chat.tree[leaf] == nil { chat.leaf = nil }
        chat.loaded = true
        place(chat)
    }

    /// Where the branch shown ends now.
    private func place(_ chat: Chat) {
        let tree = chat.tree
        let shown = Set(chat.path.map(\.id))
        if let wanted = chat.wanted, let message = tree[wanted] {
            // A reply started elsewhere: show it when it grows out of what is on screen.
            if chat.leaf == nil || message.parentId.map({ shown.contains($0) || shown.contains(tree[$0]?.parentId ?? "") }) == true {
                chat.leaf = wanted
            }
            chat.wanted = nil
        }
        if let leaf = chat.leaf, tree[leaf] != nil {
            chat.leaf = tree.newestLeaf(under: leaf)
        } else {
            // A chat with something waiting opens on it.
            let asked = approvals.first { $0.conversationId == chat.id }?.messageId
            let last = chat.conversation?.reply?.messageId
            chat.leaf = [asked, last].compactMap { $0 }.first { tree[$0] != nil }.map(tree.newestLeaf) ?? tree.defaultLeaf()
        }
    }

    func follow(_ chat: Chat) {
        guard !closed, !engine.suspended, openID == chat.id else { return }
        for message in chat.path where message.role.known == .assistant && message.isUnfinished {
            let id = message.id
            guard chat.followers[id] == nil, chat.pending[id] == nil else { continue }
            let follower = ReplyFollower(client: client, conversationID: chat.id, message: message, pacing: pacing)
            chat.followers[id] = Task { [weak self] in
                for await snapshot in follower.states() {
                    guard let self, !closed, !Task.isCancelled else { return }
                    guard var held = chat.tree[id] else { continue }
                    held.parts = snapshot.parts
                    held.updates = snapshot.updates
                    // What is shown is up to this event: a stop, and the next follower, go from there.
                    held.eventNumber = snapshot.lastEventNumber
                    chat.drafts[id] = snapshot.drafts.isEmpty ? nil : snapshot.drafts
                    var over = false
                    switch snapshot.phase {
                    case .finished(let status): held.status = status; over = true
                    case .following: engine.succeeded()
                    case .reconnecting: break
                    case .failed(let failure):
                        chat.followers[id] = nil
                        chat.drafts[id] = nil
                        if let error = failure.signIn { _ = engine.problem(error) }
                        else { refresh(chat) }
                        return
                    }
                    chat.tree.insert([held])
                    if over {
                        chat.followers[id] = nil
                        chat.drafts[id] = nil
                        chat.epoch += 1
                        refresh(chat)
                        refreshList()
                    }
                    changed()
                }
            }
        }
    }

    func loadEarlier() {
        guard let chat = openID.flatMap({ chats[$0] }), let cursor = chat.cursor, !chat.loadingEarlier else { return }
        chat.loadingEarlier = true
        chat.earlierFailed = false
        changed()
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.messages(conversation: chat.id, cursor: cursor, limit: 100) }) {
            case .success(let page):
                chat.tree.insert(keepingNewer(page.items, in: chat))
                chat.cursor = page.nextCursor
            case .failure(let error):
                if (error as? APIError)?.code.known == .invalid_cursor { chat.loaded = false; chat.cursor = nil; refresh(chat) }
                else { _ = engine.problem(error); chat.earlierFailed = true }
            case nil: return
            }
            chat.loadingEarlier = false
            changed()
        }
    }

    func showBranch(_ message: String, _ offset: Int) {
        guard let chat = openID.flatMap({ chats[$0] }), let other = chat.tree.sibling(of: message, offset: offset) else { return }
        chat.stopFollowing()
        chat.moves += 1
        let moves = chat.moves
        if chat.tree[other] != nil {
            chat.leaf = chat.tree.newestLeaf(under: other)
            follow(chat)
            changed()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.messages(conversation: chat.id, leaf: other, limit: 100) }) {
            case .success(let page):
                chat.tree.insert(keepingNewer(page.items, in: chat))
                // Late: the user is elsewhere by now.
                if chat.moves == moves { chat.leaf = chat.tree.newestLeaf(under: other) }
                follow(chat)
                changed()
            case .failure(let error): _ = engine.problem(error)
            case nil: return
            }
        }
    }
}
#endif
