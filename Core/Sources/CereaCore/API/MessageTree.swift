import Foundation

/// A conversation's messages as a tree, built from pages in any order (the list gives the newest
/// first, so a message often arrives before its parent).
public struct MessageTree: Sendable, Equatable {
    private var byID: [String: Message] = [:]
    /// The children known of each parent, oldest first; roots are under "".
    private var childIDs: [String: [String]] = [:]

    public init(_ messages: [Message] = []) { insert(messages) }

    public var count: Int { byID.count }
    /// Every message loaded, of all branches, in no order.
    public var all: some Sequence<Message> { byID.values }
    public subscript(_ id: String) -> Message? { byID[id] }

    /// Adds or replaces messages. A message's own list of children says their order.
    public mutating func insert(_ messages: [Message]) {
        for message in messages {
            byID[message.id] = message
            let key = message.parentId ?? ""
            var siblings = childIDs[key] ?? []
            if !siblings.contains(message.id) {
                // The parent's list has the order; without it, pages come newest first.
                if let order = byID[key]?.children, order.contains(message.id) {
                    siblings.append(message.id)
                    siblings = Self.ordered(siblings, by: order)
                } else {
                    let at = siblings.firstIndex { (byID[$0]?.createdAt ?? "") > (message.createdAt ?? "") }
                    siblings.insert(message.id, at: at ?? (message.createdAt == nil ? 0 : siblings.count))
                }
                childIDs[key] = siblings
            }
            if !message.children.isEmpty, let known = childIDs[message.id] {
                childIDs[message.id] = Self.ordered(known, by: message.children)
            }
        }
    }

    private static func ordered(_ ids: [String], by order: [String]) -> [String] {
        order.filter(Set(ids).contains) + ids.filter { !order.contains($0) }
    }

    /// Removes a message and all that follows it, as deleting does.
    public mutating func remove(_ id: String) {
        guard let message = byID[id] else { return }
        let key = message.parentId ?? ""
        childIDs[key]?.removeAll { $0 == id }
        if var parent = byID[key] {
            parent.children.removeAll { $0 == id }
            byID[key] = parent
        }
        var stack = [id]
        while let next = stack.popLast() {
            byID[next] = nil
            stack += childIDs.removeValue(forKey: next) ?? []
        }
    }

    /// The ids of a message's branches, loaded or not.
    public func children(of id: String) -> [String] {
        guard let message = byID[id], !message.children.isEmpty else { return childIDs[id] ?? [] }
        return message.children + (childIDs[id] ?? []).filter { !message.children.contains($0) }
    }

    /// The messages from the oldest one loaded down to `leaf`. `complete` is false when the start of
    /// the branch has not been loaded.
    public func path(to leaf: String) -> (messages: [Message], complete: Bool) {
        var out: [Message] = []
        var seen: Set<String> = []
        var next: String? = leaf
        while let id = next, let message = byID[id], seen.insert(id).inserted {
            out.append(message)
            next = message.parentId
        }
        return (out.reversed(), !out.isEmpty && next == nil)
    }

    /// The other answers to the same message, this one among them, oldest first. Includes ids not
    /// loaded yet, when the parent says them.
    public func siblings(of id: String) -> [String] {
        guard let message = byID[id] else { return [] }
        guard let parent = message.parentId else { return childIDs[""] ?? [id] }
        let all = children(of: parent)
        return all.contains(id) ? all : all + [id]
    }

    /// "2 of 3": `index` counts from 1.
    public func position(of id: String) -> (index: Int, count: Int)? {
        let all = siblings(of: id)
        return all.firstIndex(of: id).map { ($0 + 1, all.count) }
    }

    /// The sibling `offset` places on, or nil at the ends.
    public func sibling(of id: String, offset: Int) -> String? {
        let all = siblings(of: id)
        guard let i = all.firstIndex(of: id), all.indices.contains(i + offset) else { return nil }
        return all[i + offset]
    }

    /// Down from `id` by the newest child that is loaded: what to show after switching branch.
    public func newestLeaf(under id: String) -> String {
        var at = id
        var seen: Set<String> = [id]
        while let next = children(of: at).last(where: { byID[$0] != nil }), seen.insert(next).inserted { at = next }
        return at
    }

    /// The leaf the web shows by default (`createMessagesPath`): from the newest message, down by
    /// the newest child. The newest is on the newest page, so it holds with older pages unread.
    public func defaultLeaf() -> String? {
        byID.values.max { ($0.createdAt ?? "", $0.id) < ($1.createdAt ?? "", $1.id) }
            .map { newestLeaf(under: $0.id) }
    }
}
