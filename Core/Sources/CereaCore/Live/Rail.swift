#if os(macOS) || os(Linux)
import Foundation

// The rail of a long chat marks every message the user wrote on the branch shown, also those on
// pages not listed yet, as the web interface does. Those are read into a place of their own, so
// that the transcript stays as it was until the user jumps to one.

extension ChatEngine {
    /// Lists the message `id` when it is on a page that was only read for the rail.
    @discardableResult
    public func revealRail(_ id: String) -> Bool { account?.revealRail(id) ?? false }

    /// The start of the answer to the message `id`, read when its mark is pointed at.
    public func railAnswer(_ id: String) -> String { account?.railAnswer(id) ?? "" }
}

/// A message before the listed ones, as far as the rail needs it once the message is let go.
struct RailKept {
    var id: String
    var parentID: String?
    /// Nil where the message has no mark.
    var tick: RailTick?
}

extension Account {
    /// At most this many pages of a hundred are read for the rail.
    static let railPages = 30
    /// The open chat has this long to itself before the reading starts, and between two pages.
    static let railDelay: TimeInterval = 1.5
    static let railPause: TimeInterval = 0.5

    /// The branch shown, with what was read of it for the rail.
    private func railPath(_ chat: Chat) -> [Message] {
        let listed = chat.path
        var earlier: [Message] = []
        var seen: Set<String> = []
        var next = listed.first?.parentId
        while let id = next, let message = chat.tree[id] ?? chat.beyond[id], seen.insert(id).inserted {
            earlier.append(message)
            next = message.parentId
        }
        return earlier.reversed() + listed
    }

    private func tick(_ message: Message, _ chat: Chat) -> RailTick {
        if let held = chat.ticks[message.id] { return held }
        let tick = RailTick(id: message.id, question: MessageRail.question(message))
        // What was sent does not change; an empty one may still be on its way.
        if !tick.question.isEmpty { chat.ticks[message.id] = tick }
        return tick
    }

    /// What is before the listed messages: what is held of it, and before that what was kept.
    private func railEarlier(_ chat: Chat, _ path: [Message], listed: Int) -> [RailKept] {
        let earlier = path.dropLast(listed).map {
            RailKept(id: $0.id, parentID: $0.parentId, tick: MessageRail.ticked($0) ? tick($0, chat) : nil)
        }
        guard let next = path.first?.parentId, let i = chat.railKept.firstIndex(where: { $0.id == next }) else {
            return earlier
        }
        return chat.railKept[...i] + earlier
    }

    /// The marks, given what is listed of the branch. Starts reading the rest when there is more.
    func railTicks(_ chat: Chat, partial: Bool, unsent: [Message]) -> [RailTick] {
        let listed = chat.path
        var out: [RailTick] = []
        if partial {
            let path = railPath(chat)
            if path.first?.parentId != nil { readRail(chat) }
            out = railEarlier(chat, path, listed: listed.count).compactMap(\.tick)
        }
        return out + (listed + unsent).filter(MessageRail.ticked).map { tick($0, chat) }
    }

    /// Left: the marks stay, the messages read for them are let go.
    func leaveRail(_ chat: Chat) {
        if chat.beyond.count > 0 { chat.railKept = railEarlier(chat, railPath(chat), listed: chat.path.count) }
        chat.dropRailPages()
    }

    private func mayReadRail(_ chat: Chat) -> Bool {
        !closed && !engine.suspended && engine.appActive && openID == chat.id && !chat.railFailed
            && chat.railPagesRead < Self.railPages
    }

    private func railCursor(_ chat: Chat) -> String? {
        chat.beyondCursor ?? (chat.railPagesRead == 0 ? chat.cursor : nil)
    }

    /// Reads on, page by page, until the start of the chat. It stops while the app is inactive and
    /// is started again by the next change.
    private func readRail(_ chat: Chat) {
        guard chat.railTask == nil, mayReadRail(chat), railCursor(chat) != nil else { return }
        let epoch = chat.railEpoch
        chat.railTask = Task { [weak self, pacing] in
            var wait = Self.railDelay
            while !Task.isCancelled {
                // A mark that was clicked is not kept waiting.
                if chat.railWanted == nil { try? await pacing.sleep(wait) }
                wait = Self.railPause
                guard let self, !Task.isCancelled, chat.railEpoch == epoch else { return }
                guard mayReadRail(chat), let cursor = railCursor(chat) else { break }
                let result = await attempt { try await self.client.messages(conversation: chat.id, cursor: cursor, limit: 100) }
                // Stopped, or the chat was read anew since.
                guard !Task.isCancelled, chat.railEpoch == epoch else { return }
                guard case .success(let page)? = result else {
                    chat.railFailed = true
                    if chat.railWanted != nil {
                        chat.railWanted = nil
                        chat.earlierFailed = true
                        changed()
                    }
                    break
                }
                chat.railPagesRead += 1
                chat.beyond.insert(page.items)
                chat.beyondCursor = page.nextCursor
                if let wanted = chat.railWanted, chat.beyond[wanted] != nil {
                    chat.railWanted = nil
                    _ = revealRail(wanted)
                }
                changed()
            }
            if !Task.isCancelled, chat.railEpoch == epoch { chat.railTask = nil }
        }
    }

    /// True when the message is listed, or will be once it has been read.
    func revealRail(_ id: String) -> Bool {
        guard let chat = openChat else { return false }
        if chat.tree[id] != nil { return true }
        guard chat.beyond[id] != nil else {
            guard chat.railKept.contains(where: { $0.id == id }) else { return false }
            chat.railWanted = id
            chat.railFailed = false
            // At once, not after the wait under way.
            chat.stopReadingRail()
            readRail(chat)
            return chat.railTask != nil
        }
        chat.tree.insert(chat.beyond.all.filter { chat.tree[$0.id] == nil }
            .sorted { ($0.createdAt ?? "", $0.id) < ($1.createdAt ?? "", $1.id) })
        // What was read for the rail reaches further than what was listed: the next page follows it.
        chat.cursor = chat.beyondCursor
        chat.earlierFailed = false
        changed()
        return true
    }

    func railAnswer(_ id: String) -> String {
        guard let chat = openChat else { return "" }
        return MessageRail.answer(railPath(chat), to: id)
    }
}
#endif
