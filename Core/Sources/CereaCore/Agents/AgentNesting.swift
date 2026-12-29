// How a folder's sessions are listed under their computer, as the web's sidebar does: a sub-agent,
// and a session another one started, stand under it while both are in the folder.
#if !os(iOS)
import Foundation

/// A sub-agent: it has no row in the list of sessions.
public struct AgentSubRow: Identifiable, Equatable, Sendable {
    public var id: AgentRef
    public var title: String
    public var folderID: String
    /// The session it works for.
    public var parent: AgentRef
    public var mark: AgentRow.Mark
    public init(id: AgentRef, title: String, folderID: String, parent: AgentRef, mark: AgentRow.Mark = .none) {
        self.id = id; self.title = title; self.folderID = folderID; self.parent = parent; self.mark = mark
    }
}

public struct AgentNode: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case session
        case subagent
        /// A session of its own that another one started.
        case started
    }
    public var id: AgentRef
    public var title: String
    public var mark: AgentRow.Mark
    public var kind: Kind
    /// Of a sub-agent listed on its own (its session is in another folder): that session's title,
    /// empty when it is not listed at all.
    public var from: String? = nil
    public var children: [AgentNode] = []
    public init(id: AgentRef, title: String, mark: AgentRow.Mark, kind: Kind, from: String? = nil,
                children: [AgentNode] = []) {
        self.id = id; self.title = title; self.mark = mark; self.kind = kind; self.from = from
        self.children = children
    }
}

public enum AgentNesting {
    /// Nested rows shown under a session until it is opened.
    public static let shown = 2

    /// `rows` and `subagents` are all there are, newest first; a chain is flattened under its first.
    public static func folder(_ folder: String, computer: String, rows: [AgentRow], subagents: [AgentSubRow],
                              showSubagents: Bool) -> [AgentNode] {
        let here = rows.filter { $0.id.computer == computer && $0.folderID == folder }
        let subs = showSubagents ? subagents.filter { $0.id.computer == computer && $0.folderID == folder } : []
        let listed = Set(here.map(\.id) + subs.map(\.id))
        var above: [AgentRef: AgentRef] = [:]
        for row in here { if let by = row.startedBy, by != row.id, listed.contains(by) { above[row.id] = by } }
        for sub in subs where listed.contains(sub.parent) && sub.parent != sub.id { above[sub.id] = sub.parent }
        // One that is its own ancestor nests nowhere.
        func top(_ ref: AgentRef) -> AgentRef? {
            var seen: Set<AgentRef> = [ref], at = ref
            while let next = above[at] {
                guard seen.insert(next).inserted else { return nil }
                at = next
            }
            return at
        }
        var under: [AgentRef: [AgentNode]] = [:]
        var tops: [AgentNode] = []
        let nodes: [AgentNode] = here.map { AgentNode(id: $0.id, title: $0.title, mark: $0.mark,
                                                      kind: above[$0.id] == nil ? .session : .started) }
            + subs.map { sub in
                var node = AgentNode(id: sub.id, title: sub.title, mark: sub.mark, kind: .subagent)
                if above[sub.id] == nil { node.from = rows.first { $0.id == sub.parent }?.title ?? "" }
                return node
            }
        for node in nodes {
            if let first = top(node.id), first != node.id { under[first, default: []].append(node) }
            else { tops.append(node) }
        }
        return tops.map { node in
            var node = node
            node.children = under[node.id] ?? []
            return node
        }
    }

    /// The children on screen: the first ones, and the one the window shows.
    public static func visible(_ node: AgentNode, all: Bool, current: AgentRef?) -> [AgentNode] {
        all ? node.children : node.children.enumerated()
            .filter { $0.offset < shown || $0.element.id == current }.map(\.element)
    }
}
#endif
