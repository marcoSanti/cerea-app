import Foundation

// Folders, files, git, terminals, cloud environments and the per-session calls. Tolerant: unknown
// fields are ignored, and what may gain values is `Open` or a plain string.

public struct CodeWorkspace: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    public var isGitRepo: Bool?
    public var worktreeOf: String?
    public var branch: String?

    public init(id: String, name: String, path: String, isGitRepo: Bool? = nil, worktreeOf: String? = nil,
                branch: String? = nil) {
        self.id = id; self.name = name; self.path = path; self.isGitRepo = isGitRepo
        self.worktreeOf = worktreeOf; self.branch = branch
    }
}

public struct CodeFolderSuggestion: Decodable, Hashable, Sendable, Identifiable {
    public var path: String
    public var name: String
    public var isGitRepo: Bool?
    public var leadsToRoot: Bool?
    public var id: String { path }
}

public struct CodeFileEntry: Decodable, Hashable, Sendable, Identifiable {
    public struct Link: Decodable, Hashable, Sendable {
        public var target: String?
        public var escapes: Bool?
        public var dangling: Bool?
    }
    public var name: String
    public var path: String
    /// `file`, `directory`, `symlink` or another.
    public var type: String
    public var size: Int?
    public var mtime: String?
    public var revision: String?
    public var hidden: Bool?
    public var ignored: Bool?
    public var redacted: Bool?
    public var symlink: Link?
    public var id: String { path }
    public var isDirectory: Bool { type == "directory" || type == "dir" }

    public init(name: String, path: String, type: String, size: Int? = nil, revision: String? = nil,
                hidden: Bool? = nil, ignored: Bool? = nil, redacted: Bool? = nil, symlink: Link? = nil) {
        self.name = name; self.path = path; self.type = type; self.size = size; self.revision = revision
        self.hidden = hidden; self.ignored = ignored; self.redacted = redacted; self.symlink = symlink
    }
}

public struct CodeFileList: Decodable, Sendable {
    public var path: String?
    @Lossy public var entries: [CodeFileEntry]
    public var truncated: Bool?
}

public struct CodeFileContent: Decodable, Sendable {
    public var path: String
    public var revision: String?
    public var size: Int?
    public var offset: Int?
    public var length: Int?
    public var eof: Bool?
    /// `text`, `image` or `binary`.
    public var kind: String
    public var mime: String?
    public var encoding: String?
    public var content: String?
}

public struct CodeFileStatus: Decodable, Sendable {
    public struct Entry: Decodable, Hashable, Sendable {
        public var path: String
        public var x: String?
        public var y: String?
        public var origPath: String?
    }
    public var isGitRepo: Bool?
    public var branch: String?
    @Lossy public var entries: [Entry]
    public var truncated: Bool?
}

public struct CodeSearchResult: Decodable, Sendable {
    public struct Match: Decodable, Hashable, Sendable {
        public var path: String
        public var line: Int
        public var column: Int?
        public var text: String
    }
    public var paths: [String]?
    public var matches: [Match]?
    public var truncated: Bool?
}

public struct CodeGitState: Decodable, Sendable {
    public struct Change: Decodable, Hashable, Sendable, Identifiable {
        public var path: String
        public var origPath: String?
        /// What happened, as a word: `added`, `modified`, `deleted`, `renamed`, `copied`,
        /// `type_changed` or `untracked`. `staged` is nil when nothing is staged.
        public var staged: String?
        public var unstaged: String?
        public var conflicted: Bool?
        public var id: String { path }

        public init(path: String, origPath: String? = nil, staged: String? = nil, unstaged: String? = nil,
                    conflicted: Bool? = nil) {
            self.path = path; self.origPath = origPath; self.staged = staged; self.unstaged = unstaged
            self.conflicted = conflicted
        }
    }
    /// The letter git uses for a word of `Change`; one that is new shows as modified.
    public static func letter(_ word: String?) -> String {
        switch word {
        case "added": "A"
        case "deleted": "D"
        case "renamed": "R"
        case "copied": "C"
        case "type_changed": "T"
        case "untracked": "?"
        case nil: ""
        default: "M"
        }
    }

    public var branch: String?
    public var detached: Bool?
    public var head: String?
    @Lossy public var changes: [Change]
    public var truncated: Bool?
}

public struct CodeBranches: Decodable, Sendable {
    public struct Branch: Decodable, Hashable, Sendable, Identifiable {
        public var name: String
        public var current: Bool?
        public var id: String { name }
    }
    public var current: String?
    public var detached: Bool?
    @Lossy public var branches: [Branch]
}

public struct CodeCommit: Decodable, Sendable {
    public var commit: String?
    public var summary: String?
    public var output: String?
}

public struct CodeGitDiff: Decodable, Sendable {
    public var path: String
    public var staged: Bool?
    public var comparedWith: String?
    public var before: String?
    public var after: String?
    public var binary: Bool?
    public var newFile: Bool?
    public var deleted: Bool?
    public var large: Bool?
    public var reason: String?
}

public struct CodeTerminal: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var workspaceId: String?
    public var name: String
    public var cwd: String?
    public var shell: String?
    public var cols: Int?
    public var rows: Int?
    /// `running` or `exited`.
    public var state: String?
    public var exitCode: Int?
    public var signal: String?
    public var exited: Bool { state == "exited" }

    public init(id: String, name: String, state: String? = "running", exitCode: Int? = nil) {
        self.id = id; self.name = name; self.state = state; self.exitCode = exitCode
    }
}

public struct CodeCloudEnvironment: Decodable, Hashable, Sendable, Identifiable {
    public struct Machine: Decodable, Hashable, Sendable {
        public struct Limits: Decodable, Hashable, Sendable {
            public var memoryMb: Double?
            public var cpus: Double?
            public var diskMb: Double?
        }
        public struct Restart: Decodable, Hashable, Sendable {
            public var galopinVersion: String?
            public var differsFromRunning: Bool?
        }
        public var state: String?
        public var diskMb: Double?
        public var limits: Limits?
        public var idleStopMinutes: Double?
        public var restartImage: Restart?
    }
    public var id: String
    public var name: String
    /// `creating`, `starting`, `ready`, `stopping`, `stopped`, `failed` and others.
    public var state: String
    public var creating: Bool?
    public var note: String?
    public var stopped: String?
    public var computerId: String?
    public var machine: Machine?
    public var error: String?

    public init(id: String, name: String, state: String, creating: Bool? = nil, note: String? = nil,
                stopped: String? = nil, computerId: String? = nil, machine: Machine? = nil, error: String? = nil) {
        self.id = id; self.name = name; self.state = state; self.creating = creating; self.note = note
        self.stopped = stopped; self.computerId = computerId; self.machine = machine; self.error = error
    }
}

public struct CodeCloudList: Decodable, Sendable {
    public struct Access: Decodable, Sendable {
        public var available: Bool?
        public var reason: String?
    }
    public var enabled: Bool?
    public var reason: String?
    public var hostAvailable: Bool?
    public var gatewayAccess: Access?
    public var limit: Int?
    public var used: Int?
    @Lossy public var environments: [CodeCloudEnvironment]
}

// MARK: Per session

public struct CodeUsage: Decodable, Sendable {
    public struct Figures: Decodable, Sendable {
        public var requests: Int?
        public var promptTokens: Int?
        public var completionTokens: Int?
        public var cachedPromptTokens: Int?
        public var cost: String?
    }
    public var available: Bool?
    public var currency: String?
    public var session: Figures?
    public var window: Figures?
}

public struct CodeRules: Decodable, Sendable {
    public struct Rule: Decodable, Hashable, Sendable {
        public var permission: String
        public var pattern: String
        public var action: String
        public var source: String?
    }
    public struct Exception_: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var permission: String
        @Lossy public var patterns: [String]
        public var agentId: String?
        public var removable: Bool?
        public var grantedAt: String?
    }
    public var permissions: String?
    @Lossy public var rules: [Rule]
    @Lossy public var exceptions: [Exception_]
}

public struct CodeReviewerStatus: Decodable, Sendable {
    public var available: Bool?
    public var degraded: Bool?
    public var noDecisionModel: Bool?
    public var perClass: [String: JSONValue]?
}

public struct CodeSessionConnectors: Decodable, Sendable {
    public struct Option: Decodable, Hashable, Sendable, Identifiable {
        public var key: String
        public var name: String
        public var summary: String?
        public var detail: String?
        public var unavailable: String?
        public var locked: Bool?
        public var id: String { key }

        public init(key: String, name: String, summary: String? = nil, unavailable: String? = nil, locked: Bool? = nil) {
            self.key = key; self.name = name; self.summary = summary; self.unavailable = unavailable; self.locked = locked
        }
    }
    @Lossy public var options: [Option]
    @Lossy public var selected: [String]
}

public struct CodeReviewMark: Codable, Hashable, Sendable {
    public var path: String
    public var pair: String
    public var kept: Bool
    public var deleted: Bool
    public var keptHunks: [String]
    public var reverted: [String]

    public init(path: String, pair: String, kept: Bool = false, deleted: Bool = false, keptHunks: [String] = [],
                reverted: [String] = []) {
        self.path = path; self.pair = pair; self.kept = kept; self.deleted = deleted
        self.keptHunks = keptHunks; self.reverted = reverted
    }

    private enum Key: String, CodingKey { case path, pair, kept, deleted, keptHunks, reverted }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        path = try c.decode(String.self, forKey: .path)
        pair = try c.decode(String.self, forKey: .pair)
        kept = (try? c.decode(Bool.self, forKey: .kept)) ?? false
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
        keptHunks = (try? c.decode([String].self, forKey: .keptHunks)) ?? []
        reverted = (try? c.decode([String].self, forKey: .reverted)) ?? []
    }
}

public struct CodeHandoff: Decodable, Sendable {
    public var computerId: String
    public var agent: AgentRecord
}
