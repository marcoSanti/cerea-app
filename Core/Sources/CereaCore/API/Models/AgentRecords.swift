import Foundation

// Agent sessions on the user's computers (`/api/v3/computers`, `/workspaces`, `/agents`). Named
// apart from the web routes' types (Agents.swift) and from what the screens show (AgentsState).

/// What the app needs of a computer to list its sessions (`GET /computers?include=agents`).
public struct AgentMachine: Decodable, Sendable, Identifiable, Redacted {
    public struct Agents: Decodable, Sendable {
        public struct Detail: Decodable, Sendable {
            /// `ok`, `expiring` or `expired`.
            public var credential: String?
            /// `service`, `system_service`, `terminal`, `mac_app`, `desktop_app` or `docker`.
            public var runMode: String?
            public var cloudEnvironmentId: String?
            public struct Engine: Decodable, Sendable {
                public var id: String
                public var capabilities: [String: JSONValue]?
            }
            public struct Web: Decodable, Sendable {
                public var workspaceRoots: [String]?
            }
            /// What galopin there can do (`files`, `git`, `terminal`…), and what its owner allows.
            public var capabilities: [String: JSONValue]?
            public var policy: [String: JSONValue]?
            public var engines: [Engine]?
            public var web: Web?
        }
        public var used: Bool
        public var neverReview: Bool?
        public var detail: Detail?
    }
    public var id: String
    public var name: String
    public var machineId: String?
    public var kind: String?
    public var pending: Bool?
    public struct Galopin: Decodable, Sendable {
        public struct Upgrade: Decodable, Sendable {
            public struct Run: Decodable, Sendable {
                public var state: String
                public var targetVersion: String?
            }
            public var available: Bool?
            public var possible: Bool?
            public var how: String?
            @Soft public var run: Run?
        }
        public var version: String?
        public var upgrade: Upgrade?

        public var info: GalopinInfo {
            var run: GalopinInfo.Run?
            if let found = upgrade?.run {
                // A state a newer server made up is not shown.
                let state: GalopinInfo.Run.State? = switch found.state {
                case "running": .running
                case "done": .done
                case "failed": .failed
                default: nil
                }
                run = state.map { GalopinInfo.Run(state: $0, target: found.targetVersion ?? "") }
            }
            return GalopinInfo(version: version, outdated: upgrade?.available == true,
                               possible: upgrade?.possible == true, how: upgrade?.how, run: run)
        }
    }
    public var enrollAgain: String?
    public var galopin: Galopin?
    public var online: Bool
    public var lastSeenAt: String?
    public var agents: Agents?
}

public struct WorkspaceRecord: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    public var isGitRepo: Bool?
    public var worktreeOf: String?
    public var branch: String?
}

public enum AgentState: String, Sendable { case idle, running, waiting_approval, error, gone }
public enum AgentPermissionWire: String, Sendable { case deny, ask, auto, allow }

/// A time, parsed once when it is read: the lists are sorted by it at every change.
public struct AgentTime: Decodable, Hashable, Sendable {
    public let date: Date?
    public init(from decoder: any Decoder) throws {
        date = parseDate(try decoder.singleValueContainer().decode(String.self))
    }
}

public struct AgentRecord: Decodable, Hashable, Sendable, Identifiable {
    public struct Starter: Decodable, Hashable, Sendable {
        public var agentId: String
        /// Set when it is on another computer.
        public var computerId: String?
        public var title: String?
    }
    public var id: String
    public var workspaceId: String
    public var engineId: String
    public var title: String
    public var state: Open<AgentState>
    /// Of a top session with its sub-agents; absent when there is nothing to show.
    public var treeState: Open<AgentState>?
    public var createdAt: String?
    public var updatedAt: AgentTime?
    public var modeId: String?
    public var modelId: String?
    public var effort: String?
    public var permissions: Open<AgentPermissionWire>?
    public var parentId: String?
    public var rootId: String?
    public var startedBy: Starter?
    /// Of the session's sub-agents, while it has any.
    public var subagents: Children?
    public struct Children: Decodable, Hashable, Sendable {
        public var total: Int?
        public var running: Int?
        public var waiting: Int?
    }
    /// Limits from before the permissions last changed still hold.
    public var staleDeny: Bool?
    public var stalePolicy: Bool?
}

/// A page of `GET /agents`: `complete` false when a session that is missing may still be there.
public struct AgentListPage: Decodable, Sendable {
    @Lossy public var items: [AgentRecord]
    public var nextCursor: String?
    public var complete: Bool?
}

public struct AgentDetail: Decodable, Sendable {
    public var agent: AgentRecord
    public var cwd: String?
    public var enrollmentExpired: Bool?
}

public struct AgentChatLink: Decodable, Hashable, Sendable, Identifiable {
    public var computerId: String
    public var agentId: String
    /// Empty for a detached one.
    public var conversationId: String
    public var archived: Bool?
    /// Kept as its own: in no chat, whatever started it.
    public var detached: Bool?
    public var id: String { computerId + "\n" + agentId }
}

public struct AgentEngine: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var version: String?
}

public struct AgentEngineModel: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var isDefault: Bool?
    public var images: Bool?
    @Lossy public var efforts: [String]
}

public struct AgentEngineMode: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var description: String?
}

public struct AgentCommandRecord: Decodable, Hashable, Sendable, Identifiable {
    public var name: String
    public var description: String?
    public var templateHash: String?
    /// `builtin`, `machine` or `project` (from the folder's repository).
    public var origin: String?
    public var shell: Bool?
    public var shellSnippets: [String]?
    public var fileRefs: [String]?
    public var id: String { name }

    /// Whether the user is asked before it runs for the first time.
    var needsWord: Bool {
        origin == "project" || shell == true || shellSnippets?.isEmpty == false || fileRefs?.isEmpty == false
    }
}

public struct AgentChangedFile: Decodable, Hashable, Sendable {
    public var path: String
    /// `added`, `modified` or `deleted`.
    public var status: String?
    public var oldText: String
    public var newText: String
    public var binary: Bool?
    public var large: Bool?
    public var redacted: Bool?
}

public struct AgentChangesRecord: Decodable, Sendable {
    /// `git`, `events` or `uncommitted`.
    public var source: String?
    /// `turn`, `session` or `workspace`.
    public var scope: String?
    public var truncated: Bool?
    public var computerOutdated: Bool?
    @Lossy public var files: [AgentChangedFile]
}

public struct AgentSubagentRecord: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    /// `running`, `completed`, `failed` or `canceled`.
    public var status: String
    /// The `uuid` of the parent's tool call that started it.
    public var toolCallId: String?
}

/// Something an agent waits to be allowed, or asks. Its card is a chat's (`card`), with the
/// session it is of.
public struct AgentAsk: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var computerId: String
    public var agentId: String
    public var rootAgentId: String
    public var agentTitle: String?
    /// The most an "always" may let through.
    public var alwaysCovers: [String]?
    /// The fields an approval of a chat has. Its `conversationId` is empty.
    public var card: Approval

    private enum Key: String, CodingKey { case id, computerId, agentId, rootAgentId, agentTitle, alwaysCovers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        computerId = try c.decode(String.self, forKey: .computerId)
        agentId = try c.decode(String.self, forKey: .agentId)
        rootAgentId = try c.decode(String.self, forKey: .rootAgentId)
        agentTitle = try c.decodeIfPresent(String.self, forKey: .agentTitle)
        alwaysCovers = try c.decodeIfPresent([String].self, forKey: .alwaysCovers)
        var all = try decoder.singleValueContainer().decode([String: JSONValue].self)
        all["conversationId"] = .string("")
        // Every field or none: an ask shown in part must not be allowed.
        guard let card = JSONValue.object(all).decode(Approval.self) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "ask"))
        }
        self.card = card
    }
}

/// A list of asks: `complete` false when the computer could not look at every session.
public struct AgentAskPage: Decodable, Sendable {
    @Lossy public var items: [AgentAsk]
    public var nextCursor: String?
    public var complete: Bool?
}

/// A message of a session: a chat's message, and what only agents' have.
public struct AgentWireMessage: Decodable, Hashable, Sendable, Identifiable {
    public struct Command: Decodable, Hashable, Sendable {
        public var name: String
        public var arguments: String
    }
    public var message: Message
    /// Of a user message: the id it was sent with.
    public var messageId: String?
    public var command: Command?
    public var id: String { message.id }

    public init(message: Message, messageId: String? = nil, command: Command? = nil) {
        self.message = message; self.messageId = messageId; self.command = command
    }

    private enum Key: String, CodingKey { case messageId, command }

    public init(from decoder: Decoder) throws {
        message = try Message(from: decoder)
        let c = try decoder.container(keyedBy: Key.self)
        messageId = try c.decodeIfPresent(String.self, forKey: .messageId)
        command = try? c.decodeIfPresent(Command.self, forKey: .command)
    }
}

public struct AgentMessagePage: Decodable, Sendable {
    @Lossy public var items: [AgentWireMessage]
    public var hasMore: Bool?
    public var before: String?
    public init(items: [AgentWireMessage], hasMore: Bool?, before: String? = nil) {
        _items = Lossy(wrappedValue: items); self.hasMore = hasMore; self.before = before
    }
}
