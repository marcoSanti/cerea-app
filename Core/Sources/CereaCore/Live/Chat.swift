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
    /// Texts read for artifact versions that build on a deleted one, and those on their way.
    var wholes: [ArtifactWholeKey: String] = [:]
    var wholeReads: [ArtifactWholeKey: Task<String?, Never>] = [:]
    var conversation: Conversation?
    /// The model the lists were read again for since the chat was opened, and the one that was not
    /// held by a read that went through.
    var modelAsked: String?
    var modelSought: String?
    /// Reads of the lists for it that failed.
    var modelFailures = 0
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
    /// The read of the conversation under way.
    var reading: Task<Read, Never>?
    var again = false
    /// The page of older messages on its way.
    var earlierRead: Task<Bool, Never>?
    var loadingEarlier: Bool { earlierRead != nil }
    /// Pages of older messages read for an artifact's whole text.
    var wholePagesRead = 0
    var earlierFailed = false
    /// Older messages read for the rail only, and where the next page of them starts.
    var beyond = MessageTree()
    var beyondCursor: String?
    var railPagesRead = 0
    /// Reads those pages in the background while the chat is open.
    var railTask: Task<Void, Never>?
    /// What is left of them once the chat is left: the marks, not the messages. Oldest first.
    var railKept: [RailKept] = []
    /// A mark clicked whose message is not read yet: listed as soon as it is.
    var railWanted: String?
    /// A page did not come: tried again when the chat is opened again.
    var railFailed = false
    /// Raised when the chat is read anew: a page on its way for the rail is dropped.
    var railEpoch = 0
    var ticks: [String: RailTick] = [:]

    func forgetRail() {
        dropRailPages()
        railKept = []
        railFailed = false
    }

    /// Lets go of what was read for the rail; the reading stops.
    func dropRailPages() {
        stopReadingRail()
        beyond = MessageTree()
        beyondCursor = nil
        railPagesRead = 0
        railWanted = nil
        railEpoch += 1
    }

    func stopReadingRail() {
        railTask?.cancel()
        railTask = nil
    }

    /// Sends not accepted yet, by reply id.
    var pending: [String: PendingSend] = [:]
    var followers: [String: Task<Void, Never>] = [:]
    /// What each followed reply is writing now, not logged yet.
    var drafts: [String: [ReplyDraft]] = [:]
    var attachments: [PendingFile] = []
    /// Messages the server holds for a later turn, oldest first.
    var waiting: [WaitingMessage] = []
    /// Messages on their way into that queue.
    var adding: [AddingMessage] = []
    var addingTask: Task<Void, Never>?
    var addingRun = 0
    /// Messages being taken back, by id.
    var withdrawing: [String: Withdrawal] = [:]
    /// Ends when what has been asked to be taken back has been.
    var takingChain: Task<Void, Never>?
    /// The ids of the queued messages in the order written.
    var written: [String] = []
    /// Files being read from the server for the box.
    var fetching = 0
    /// The files of the messages added from here, to put back into the box.
    var waitingFiles: [String: [PendingFile]] = [:]
    /// Replies that Stop was pressed for here.
    var stopping: Set<String> = []
    /// What was put back into the box since it was last sent from, in the order written.
    var returned: [(id: String, text: String)] = []
    /// "Stop and send": what goes once the reply has stopped.
    var stopSending: AddingMessage?
    /// Stop was pressed here: what the server holds back comes to this box at once.
    var stoppedHere = false
    var heldSince: (id: String, at: TimeInterval)?
    var takingHeld = false
    var waitingPoll: Task<Void, Never>?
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

    /// Where a queued message stands among them.
    func place(_ id: String) -> Int { written.firstIndex(of: id) ?? written.count }

    /// The server's list, oldest first: what is not known here yet goes where it stands in it.
    func note(_ ids: [String]) {
        var at = 0
        for id in ids {
            if let known = written.firstIndex(of: id) { at = known + 1 }
            else { written.insert(id, at: at); at += 1 }
        }
    }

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
        stopReadingRail()
        for send in pending.values { send.task?.cancel() }
        addingTask?.cancel()
        waitingPoll?.cancel()
        for file in waitingFiles.values.joined() { file.task?.cancel() }
        for attachment in attachments { attachment.task?.cancel() }
    }

    /// Sends that did not get through, in the order they were made.
    var unsent: [PendingSend] {
        pending.values.filter { $0.problem != nil }.sorted { $0.order < $1.order }
    }

    /// Nothing of the user's would be lost with it.
    var forgettable: Bool { !isNew && adding.isEmpty && withdrawing.isEmpty && stopSending == nil && !takingHeld && fetching == 0 && pending.isEmpty && attachments.isEmpty && followers.isEmpty && changing == nil }

    /// The branch shown, oldest first.
    var path: [Message] { (leaf ?? tree.defaultLeaf()).map { tree.path(to: $0).messages } ?? [] }

    /// Stop was pressed here and the reply has not ended yet.
    var stopPending: Bool {
        pending.values.contains { $0.problem == nil && $0.stopRequested }
            || path.contains { $0.role.known == .assistant && $0.isUnfinished && stopping.contains($0.id) }
    }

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
    /// What "Try Again" with another model or effort changed, to put back if it is not taken.
    var modelBefore: String?
    var effortBefore: String??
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
        if let previous = openID.flatMap({ chats[$0] }) {
            previous.stopFollowing()
            leaveRail(previous)
        }
        openID = id
        if let id {
            let chat = chats[id] ?? Chat(id: id)
            chats[id] = chat
            uses += 1
            chat.used = uses
            forgetOldChats()
            chat.failed = false
            chat.stale = false
            (chat.modelAsked, chat.modelSought, chat.modelFailures) = (nil, nil, 0)
            if chat.railFailed { chat.railFailed = false }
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
        var kept = Self.kept
        #if DEBUG
        if OpeningHooks.keepsNoChats { kept = 0 }
        #endif
        guard chats.count > kept else { return }
        let old = chats.values.filter { $0.id != openID && $0.forgettable }.sorted { $0.used < $1.used }
        for chat in old.prefix(chats.count - kept) { chats[chat.id] = nil }
    }

    /// The newest messages a chat is opened with: it shows before all of them have come.
    static let firstPage = 16
    /// The first page is drawn before the next one is asked for.
    static let nextDelay: TimeInterval = 0.3

    /// Reads the chat again: the cached copy stays on screen meanwhile.
    func refresh(_ chat: Chat) {
        guard !closed, !chat.isNew else { return }
        // Reading marks it read: not while the user is elsewhere. A chat not shown yet is read.
        if chat.loaded, !engine.appActive { chat.stale = true; return }
        if chat.reading != nil { chat.again = true; return }
        chat.reading = Task { [weak self] in
            guard let self else { return .failed }
            var last: Read
            repeat {
                chat.again = false
                last = await read(chat)
                if last == .stale { chat.again = true }
            } while chat.again && !closed
            chat.reading = nil
            return last
        }
    }

    /// The page before the first one, soon after it: it holds the earlier versions of the artifacts
    /// shown, and what the user scrolls up to. The transcript does not lay it out until then.
    private func readNext(_ chat: Chat) {
        let cursor = chat.cursor
        Task { [weak self, pacing] in
            try? await pacing.sleep(Self.nextDelay)
            guard let self, !closed, !engine.suspended, openID == chat.id, chats[chat.id] === chat,
                  chat.cursor == cursor else { return }
            _ = earlierPage(of: chat)
        }
    }

    /// A read of the open chat that starts from now, in turn with its other reads. False when it did
    /// not come.
    private func readAgain(_ chat: Chat) async -> Bool {
        guard openID == chat.id, engine.appActive else { return false }
        refresh(chat)
        let read = await chat.reading?.value
        return read == .done
    }

    /// One read of the conversation and its newest messages.
    @discardableResult
    func read(_ chat: Chat) async -> Read {
        let id = chat.id, epoch = chat.epoch
        let queues = queuesOnServer
        // Only with nothing held: a short page over older ones could leave a gap.
        let first = !chat.loaded && chat.tree.count == 0
        let asked = [chat.wanted].compactMap { $0 }
            + approvals.filter { $0.conversationId == id }.compactMap(\.messageId)
        let result = await attempt {
            let conversation = try await self.client.conversation(id)
            // Before the messages: one that is gone from this list has its message in the page.
            let waiting = queues ? try? await self.client.waitingMessages(conversation: id) : nil
            var page = try await self.client.messages(conversation: id, limit: first ? Self.firstPage : 100)
            // What the chat opens on has to be in it.
            if first, page.nextCursor != nil {
                let needed = asked + [conversation.reply?.messageId].compactMap { $0 }
                if !Set(needed).isSubset(of: page.items.map(\.id)) {
                    page = try await self.client.messages(conversation: id, limit: 100)
                }
            }
            return (conversation, page, waiting)
        }
        switch result {
        case .success(let (conversation, page, waiting)):
            // Something was sent or finished since: this page would undo it.
            guard chat.epoch == epoch else { return .stale }
            if chat.changing == nil { chat.conversation = conversation }
            apply(page, to: chat)
            if let waiting { takeWaiting(waiting, in: chat) }
            markedRead(chat.id)
            chat.failed = false
            chat.stale = false
            if openID == chat.id { follow(chat) }
            changed()
            if first, chat.cursor != nil { readNext(chat) }
            return .done
        case .failure(let error):
            let problem = engine.problem(error)
            // A proxy's 404 while the server starts is not its word that the chat is gone.
            if problem == .gone, (error as? APIError)?.named != false {
                abandonWaiting(chat)
                gone.insert(chat.id)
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

    /// The whole text of the open chat's newest version of an artifact that builds on a deleted one
    /// (`ChatItems.wholeKey`). Nil when it cannot be read.
    func wholeArtifact(_ identifier: String) async -> String? {
        guard let chat = openChat else { return nil }
        if transcript(chat).items.wholeKey(identifier) != nil { await readAllEarlier(chat) }
        guard openID == chat.id else { return nil }
        let items = transcript(chat).items
        guard !items.unread, let key = items.wholeKey(identifier) else {
            // Read meanwhile.
            let latest = items.artifact(identifier)?.latest
            return latest.flatMap { $0.partial || $0.deleted || !$0.complete ? nil : $0.content }
        }
        let task = chat.wholeReads[key] ?? Task { await self.readWhole(key, in: chat) }
        chat.wholeReads[key] = task
        let text = await task.value
        chat.wholeReads[key] = nil
        return text
    }

    private func readWhole(_ key: ArtifactWholeKey, in chat: Chat) async -> String? {
        let answer = await attempt { try await self.client.artifactContent(conversation: chat.id, identifier: key.identifier) }
        guard case .success(let data)? = answer else {
            if case .failure(let error)? = answer { _ = engine.problem(error) }
            return nil
        }
        // A version written elsewhere since would answer for this one: the chat is read again first.
        guard await readAgain(chat), !closed else { return nil }
        let items = transcript(chat).items
        guard !items.unread, items.wholeKey(key.identifier) == key else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        chat.wholes[key] = text
        changed()
        return text
    }

    /// The pages of older messages read for a whole text, at most, in a chat.
    static let wholePages = 30

    /// Reads the older messages that are left: what other branches hold is known only then.
    private func readAllEarlier(_ chat: Chat) async {
        while !closed, openID == chat.id, chat.cursor != nil, chat.wholePagesRead < Self.wholePages {
            guard let page = earlierPage(of: chat), await page.value else { return }
            chat.wholePagesRead += 1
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
            chat.forgetRail()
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
        if let chat = openChat { _ = earlierPage(of: chat) }
    }

    /// The next page of older messages, shared by all who wait for it: false when it did not come.
    func earlierPage(of chat: Chat) -> Task<Bool, Never>? {
        if let reading = chat.earlierRead { return reading }
        guard let cursor = chat.cursor else { return nil }
        chat.earlierFailed = false
        let page = Task { [weak self] in
            guard let self else { return false }
            let answer = await attempt { try await self.client.messages(conversation: chat.id, cursor: cursor, limit: 100) }
            guard let answer else { return false }
            chat.earlierRead = nil
            defer { changed() }
            switch answer {
            case .success(let page):
                chat.tree.insert(keepingNewer(page.items, in: chat))
                // Unless the chat was read anew meanwhile.
                if chat.cursor == cursor { chat.cursor = page.nextCursor }
                return true
            case .failure(let error):
                if (error as? APIError)?.code.known == .invalid_cursor { chat.loaded = false; chat.cursor = nil; chat.forgetRail(); refresh(chat) }
                else { _ = engine.problem(error); chat.earlierFailed = true }
                return false
            }
        }
        chat.earlierRead = page
        changed()
        return page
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
