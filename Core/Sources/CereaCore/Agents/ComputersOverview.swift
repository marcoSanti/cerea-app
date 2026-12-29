import Foundation

#if !os(iOS)
/// The computers as their page lists them: each with its folders and their sessions, those that are
/// online first and those offline last, and above them what waits for the user. A computer that is
/// offline says old news, so none of its sessions waits.
public struct ComputersOverview: Equatable, Sendable {
    /// The sessions a folder shows before "Show All".
    public static let sessionsMost = 5

    public struct Folder: Identifiable, Equatable, Sendable {
        /// Empty for the sessions of folders that are no longer listed.
        public let id: String
        public let folder: AgentFolder?
        /// Newest first.
        public let sessions: [AgentRow]
        public var latest: [AgentRow] { Array(sessions.prefix(ComputersOverview.sessionsMost)) }
        public var more: Int { sessions.count - latest.count }
    }

    public struct Block: Identifiable, Equatable, Sendable {
        public let computer: AgentComputer
        /// It runs no coding agents: it serves connectors, or is a browser.
        public let connectorsOnly: Bool
        public let folders: [Folder]
        public var id: String { computer.id }
        public var online: Bool { computer.status == .online }
    }

    /// Those the user has to confirm, which have no block.
    public private(set) var unconfirmed: [Block] = []
    /// The sessions that need the user, of every online computer, newest first.
    public private(set) var waiting: [AgentRow] = []
    public private(set) var blocks: [Block] = []
    /// There are computers that run agents and none of them is online.
    public private(set) var allOffline = false

    public var isEmpty: Bool { unconfirmed.isEmpty && blocks.isEmpty }

    /// `others` are the computers that run no agents. One in both lists counts as one that does.
    public init(computers: [AgentComputer], others: [AgentComputer], sessions: [AgentRow]) {
        let sorted = sessions.sorted {
            let a = $0.updated ?? .distantPast, b = $1.updated ?? .distantPast
            return a != b ? a > b : ($0.id.computer, $0.id.agent) < ($1.id.computer, $1.id.agent)
        }
        var seen: Set<String> = []
        var listed: [Block] = []
        for (computer, connectorsOnly) in computers.map({ ($0, false) }) + others.map({ ($0, true) })
        where seen.insert(computer.id).inserted {
            let theirs = connectorsOnly ? [] : sorted.filter { $0.id.computer == computer.id }
            let block = Block(computer: computer, connectorsOnly: connectorsOnly,
                              folders: connectorsOnly ? [] : Self.folders(computer.folders, theirs))
            if computer.status == .unconfirmed { unconfirmed.append(block) } else { listed.append(block) }
        }
        // By status, and as the lists have them within one: the server sends them by name.
        blocks = [AgentComputer.Status.online, .expired, .offline].flatMap { status in
            listed.filter { $0.computer.status == status }
        }
        let online = Set(blocks.filter { $0.online && !$0.connectorsOnly }.map(\.id))
        waiting = sorted.filter { $0.mark == .needsYou && online.contains($0.id.computer) }
        let agents = (unconfirmed + blocks).filter { !$0.connectorsOnly }
        allOffline = !agents.isEmpty && online.isEmpty
    }

    private static func folders(_ folders: [AgentFolder], _ sessions: [AgentRow]) -> [Folder] {
        var out = folders.map { folder in
            Folder(id: folder.id, folder: folder, sessions: sessions.filter { $0.folderID == folder.id })
        }
        let known = Set(folders.map(\.id))
        let rest = sessions.filter { !known.contains($0.folderID) }
        if !rest.isEmpty { out.append(Folder(id: "", folder: nil, sessions: rest)) }
        return out
    }
}
#endif
