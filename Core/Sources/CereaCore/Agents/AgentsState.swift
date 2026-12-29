import Foundation

// What the agent screens show, as plain values, like `LiveState` for chats. The engine
// (`AgentsEngine`) makes it, the app draws it. Messages, blocks and asks are the chats' own types, so
// that one renderer draws both.

/// A session is named by its computer and its id: ids are unique only on one computer.
public struct AgentRef: Hashable, Codable, Sendable {
    public var computer: String
    public var agent: String
    public init(computer: String, agent: String) { self.computer = computer; self.agent = agent }
    /// What drafts of this session are kept by; no chat has such an id.
    public var draftKey: String { "agent/" + computer + "/" + agent }
}

// The iPhone and iPad app has an `AgentSession` of its own (Agents.swift) and no agent screens of
// these.
#if !os(iOS)
public struct AgentComputer: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case online, offline
        /// The user has to confirm it in the web interface first.
        case unconfirmed
        /// It has to be connected anew.
        case expired
    }
    public var id: String
    public var name: String
    public var status: Status
    /// A cloud environment.
    public var cloud = false
    /// A browser with the extension, not a computer.
    public var browser = false
    /// When it was last heard from, where the server says.
    public var lastSeen: Date?
    /// Online, and its folders and sessions are still on their way.
    public var reading = false
    /// How galopin is kept running there, when it says.
    public var runMode: String?
    /// The computer's galopin, when the server says.
    public var galopin: GalopinInfo?
    /// Tells this Mac's own computer apart.
    public var machineID: String?
    /// Set when only its sign-in ran out: the command that renews it, run on that computer.
    public var signInCommand: String?
    public var folders: [AgentFolder] = []
    /// Its folders or sessions could not be read; what is shown is the last heard.
    public var failed = false
    public var abilities = ComputerAbilities()
    public init(id: String, name: String, status: Status, cloud: Bool = false, folders: [AgentFolder] = []) {
        self.id = id; self.name = name; self.status = status; self.cloud = cloud; self.folders = folders
    }
}

/// A folder of a computer that agents may work in (a workspace).
public struct AgentFolder: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var isGitRepo = true
    public var branch: String? = nil
    /// Set on a git worktree.
    public var worktreeOf: String? = nil
    public init(id: String, name: String, path: String, isGitRepo: Bool = true, branch: String? = nil,
                worktreeOf: String? = nil) {
        self.id = id; self.name = name; self.path = path; self.isGitRepo = isGitRepo; self.branch = branch
        self.worktreeOf = worktreeOf
    }

    /// A folder that is named by its path goes by the last part of it, as on the web.
    static func label(_ name: String) -> String {
        name.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? name
    }
}

/// What can be done with a computer's folders: galopin's own abilities and what its owner allows.
public struct ComputerAbilities: Equatable, Sendable {
    public var files = true
    public var write = true
    public var search = true
    public var upload = true
    public var download = true
    public var folderDownload = true
    public var delete = true
    public var git = true
    public var terminal = true
    /// Its galopin keeps profiles for delegated work.
    public var delegateProfiles = false
    /// False where it was enrolled without agent tools.
    public var agentTools = true
    /// The folders under which folders may be opened; empty while not told.
    public var roots: [String] = []
    /// The reviewer never answers for this computer.
    public var neverReview = false
    public init() {}
}

/// What the engine of a session can do.
public struct SessionAbilities: Equatable, Sendable {
    public var compact = false
    public var undo = false
    /// Undoing puts the files back too (in a git repository).
    public var restoresFiles = false
    public var redo = false
    /// A fork can copy the session itself.
    public var fork = false
    public init(compact: Bool = false, undo: Bool = false, restoresFiles: Bool = false, redo: Bool = false,
                fork: Bool = false) {
        self.compact = compact; self.undo = undo; self.restoresFiles = restoresFiles; self.redo = redo
        self.fork = fork
    }
}

/// A slash command of the session's folder.
public struct AgentSlash: Identifiable, Equatable, Sendable {
    public var name: String
    public var detail: String
    public var id: String { name }
    public init(name: String, detail: String = "") { self.name = name; self.detail = detail }
}

/// The session or chat that started a session.
public struct AgentStarter: Equatable, Sendable {
    public var ref: AgentRef
    public var title: String
    public init(ref: AgentRef, title: String) { self.ref = ref; self.title = title }
}

/// A top session in the lists. Sub-agents are not listed; what they need shows on their root.
public struct AgentRow: Identifiable, Equatable, Sendable {
    public enum Mark: Equatable, Sendable { case none, working, needsYou, failed }
    public var id: AgentRef
    public var title: String
    public var computer: String
    public var folder: String
    public var folderID: String
    public var updated: Date?
    public var mark: Mark = .none
    /// The chat that started it: that chat's row carries the mark, and this has no row of its own.
    public var chatID: String? = nil
    /// The session that started it, when one did.
    public var startedBy: AgentRef? = nil
    /// Its chat is archived.
    public var chatArchived = false
    /// It can be kept as its own session, out of its chat.
    public var canKeep = false
    /// Put away with its archived chat: left out of the lists until it works or needs the user.
    public var putAway: Bool { chatArchived && mark != .working && mark != .needsYou }
    /// Listed beside the chats: it is in none, or in an archived one and at work.
    public var ownRow: Bool { chatID == nil || (chatArchived && !putAway) }
    public init(id: AgentRef, title: String, computer: String, folder: String, folderID: String,
                updated: Date? = nil, mark: Mark = .none, chatID: String? = nil) {
        self.id = id; self.title = title; self.computer = computer; self.folder = folder
        self.folderID = folderID; self.updated = updated; self.mark = mark; self.chatID = chatID
    }
}

/// How approvals work in a session.
/// From the strictest to the loosest.
public enum AgentPermissions: String, CaseIterable, Sendable {
    case plan, ask, auto, allow

    func isLooser(than other: AgentPermissions) -> Bool {
        Self.allCases.firstIndex(of: self)! > Self.allCases.firstIndex(of: other)!
    }
}

public struct AgentChoice: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var detail: String
    /// Of a model: its thinking efforts.
    public var efforts: [String]
    public init(id: String, name: String, detail: String = "", efforts: [String] = []) {
        self.id = id; self.name = name; self.detail = detail; self.efforts = efforts
    }
}

public struct AgentQueued: Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var files: Int
    public init(id: String, text: String, files: Int = 0) { self.id = id; self.text = text; self.files = files }
}

public struct AgentPlanItem: Equatable, Sendable {
    public enum State: Equatable, Sendable { case pending, running, done, cancelled }
    public var text: String
    public var state: State
    public init(text: String, state: State) { self.text = text; self.state = state }
}

/// A slash command that waits for the user's word: what it would run and read, whole.
public struct AgentCommandConfirm: Identifiable, Equatable, Sendable {
    /// The id of the message that runs it.
    public var id: String
    public var name: String
    public var arguments: String
    /// It comes from the folder's repository.
    public var fromProject: Bool
    public var runsShell: Bool
    public var shell: [String]
    public var files: [String]
    public init(id: String, name: String, arguments: String = "", fromProject: Bool = false, runsShell: Bool = false,
                shell: [String] = [], files: [String] = []) {
        self.id = id; self.name = name; self.arguments = arguments; self.fromProject = fromProject
        self.runsShell = runsShell; self.shell = shell; self.files = files
    }
    /// galopin cuts a shell line to 200 bytes and lists at most ten: at either limit, what is shown
    /// may not be all that runs.
    public var mayBeShortened: Bool { shell.count >= 10 || shell.contains { $0.utf8.count >= 200 } }
}

/// The engine's own count of what the session holds, by kind.
public struct AgentTokens: Equatable, Sendable {
    public var input: Int?
    public var output: Int?
    public var cacheRead: Int?
    public var reasoning: Int?
    public init(input: Int? = nil, output: Int? = nil, cacheRead: Int? = nil, reasoning: Int? = nil) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.reasoning = reasoning
    }
}

/// Sub-agents still at work after the session's own turn ended.
public struct AgentBackground: Equatable, Sendable {
    public var running: Int
    public var waiting: Int
    public init(running: Int, waiting: Int = 0) { self.running = running; self.waiting = waiting }
}

/// A session on screen: in the window, or beside a chat.
public struct AgentSession: Equatable, Sendable {
    public enum Turn: Equatable, Sendable {
        case idle, running
        /// It waits for an approval or an answer.
        case waiting
        case failed(String)
        /// The model's provider refuses; the engine tries again by itself.
        case retrying(attempt: Int, message: String)
    }
    public enum Link: Equatable, Sendable { case live, connecting, offline }

    public var ref: AgentRef
    public var title = ""
    public var computer = ""
    public var folder = ""
    public var phase: LiveTranscriptPhase = .loading
    public var link = Link.connecting
    /// `branch` and "try again" are never set: a session is a list.
    public var messages: [LiveMessage] = []
    public var hasEarlier = false
    public var loadingEarlier = false
    public var earlierFailed = false
    public var turn = Turn.idle
    /// Waiting for the running turn; they can be withdrawn.
    public var queued: [AgentQueued] = []
    /// The newest plan the agent wrote.
    public var plan: [AgentPlanItem] = []
    /// Of the context window, 0 to 1; nil while not known.
    public var contextUsed: Double? = nil
    /// Nil on a computer without the setting.
    public var permissions: AgentPermissions? = nil
    public var models: [AgentChoice] = []
    public var modelID: String? = nil
    public var effort: String? = nil
    public var modes: [AgentChoice] = []
    public var modeID: String? = nil
    public var workspaceID = ""
    public var engineID = ""
    public var abilities = SessionAbilities()
    /// A turn was just taken back, and that can be taken back until the next message.
    public var undone = false
    public var staleDeny = false
    public var stalePolicy = false
    public var startedBy: AgentStarter? = nil
    public var usedTokens: Int? = nil
    public var maxTokens: Int? = nil
    public var tokens: AgentTokens? = nil
    /// Nil while the turn runs or nothing works on.
    public var background: AgentBackground? = nil
    /// Nil until asked for.
    public var commands: [AgentSlash]? = nil
    public var attachments: [LiveAttachment] = []
    /// Set while a command waits for `confirmCommand` or `cancelCommand`.
    public var commandToConfirm: AgentCommandConfirm? = nil
    /// Set on a sub-agent on screen: it is read, not written to.
    public var parent: AgentRef? = nil
    /// The chat that started it.
    public var chatID: String? = nil
    public var canKeep = false
    public init(ref: AgentRef) { self.ref = ref }
}

public struct AgentFileChange: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case added, modified, deleted }
    /// Why the texts are not shown.
    public enum Hidden: Equatable, Sendable { case binary, large, protected }
    public var path: String
    public var kind: Kind
    public var hidden: Hidden?
    public var added: Int
    public var removed: Int
    public var hunks: [AgentHunk]
    /// Both sides whole, for review: empty where they are hidden.
    public var oldText = ""
    public var newText = ""
    public var id: String { path }
    public init(path: String, kind: Kind, hidden: Hidden? = nil, added: Int = 0, removed: Int = 0, hunks: [AgentHunk] = []) {
        self.path = path; self.kind = kind; self.hidden = hidden; self.added = added; self.removed = removed
        self.hunks = hunks
    }
}

/// Changed lines with three around them, as `git diff` has them.
public struct AgentHunk: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, added, removed }
        public var kind: Kind
        public var old: Int?
        public var new: Int?
        public var text: String
        public init(kind: Kind, old: Int?, new: Int?, text: String) {
            self.kind = kind; self.old = old; self.new = new; self.text = text
        }
    }
    public var lines: [Line]
    public init(lines: [Line]) { self.lines = lines }
}

public struct AgentChanges: Equatable, Sendable {
    public enum Scope: Hashable, Sendable {
        case session, uncommitted
        /// The turn that holds this message.
        case turn(String)
    }
    public var scope = Scope.session
    public var phase: LiveTranscriptPhase = .loading
    /// The computer could not tell what the session changed: these are the folder's uncommitted changes.
    public var wider = false
    public var truncated = false
    public var files: [AgentFileChange] = []
    public init() {}
}

/// What a new session needs, in the sheet that asks for it.
public struct AgentStart: Equatable, Sendable {
    public var computer: String?
    public var folder: String?
    public var engines: [AgentChoice] = []
    public var engine: String?
    public var models: [AgentChoice] = []
    public var model: String?
    public var modes: [AgentChoice] = []
    public var mode: String?
    /// Starts as the user's "Begin in"; Ask until that is read.
    public var permissions = AgentPermissions.ask
    /// What the session is called; empty takes the first line of the first message.
    public var title = ""
    /// The user's default model is not offered here: the computer's own is taken.
    public var defaultModelMissing = false
    public var loading = false
    public var starting = false
    public var problem: LiveProblem?
    public init() {}
}

public enum AgentsProblem: Equatable, Sendable {
    case offline
    /// The computer did not answer: what was asked for may have happened.
    case unsure
    case computerOffline
    /// This computer or engine can't do that.
    case notSupported
    /// What it asks changed since it was shown: look again.
    case askChanged
    case alreadyAnswered
    case server(String)
    case other
}

public struct AgentsNotice: Equatable, Sendable {
    public enum What: Equatable, Sendable { case send, stop, rename, delete, keepOwn, answer, setting, withdraw, attach, open, compact, undo }
    /// New with each notice.
    public var id: Int
    public var what: What
    public var problem: AgentsProblem
    public init(id: Int, what: What, problem: AgentsProblem) { self.id = id; self.what = what; self.problem = problem }
}

/// A session a chat started, as that chat's card shows it.
public struct AgentChatSession: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case checking, offline, missing, needsYou, working, failed, idle
        /// The server wants a recent sign-in before it says anything.
        case signInAgain
    }
    public var state: State
    /// Its approvals and questions, its sub-agents' too.
    public var asks: [LiveAsk] = []
    /// Done for now: its turn is over, with nothing running or waiting under it. A computer that
    /// sleeps keeps what was read last; one never read says nothing.
    public var finished = false
    public init(state: State, asks: [LiveAsk] = [], finished: Bool = false) {
        self.state = state; self.asks = asks; self.finished = finished
    }
}

public struct AgentsState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The server or this user has no coding agents, or no computer: nothing is shown of them.
        case hidden
        case loading
        /// The server wants a sign-in from the last 7 days before it says anything about agents.
        case signInAgain
        case failed
        case ready
    }
    public var phase = Phase.hidden
    public var computers: [AgentComputer] = []
    /// The computers that run no coding agents: those for connectors only, and browsers. They have
    /// no folders or sessions, and are only listed.
    public var others: [AgentComputer] = []
    /// Newest first.
    public var sessions: [AgentRow] = []
    public var subagents: [AgentSubRow] = []
    /// The chats with a session that works or needs the user; never `.failed`.
    public var chatMarks: [String: AgentRow.Mark] = [:]
    /// The sessions of the cards on screen (`watch`).
    public var chatSessions: [AgentRef: AgentChatSession] = [:]
    /// The session in the window; nil: a chat is there.
    public var open: AgentSession? = nil
    /// The session followed beside a chat.
    public var beside: AgentSession? = nil
    /// Of the session in the window, while its Changes panel is open.
    public var changes: AgentChanges? = nil
    /// While the new-session sheet is open.
    public var start: AgentStart? = nil
    public var notice: AgentsNotice? = nil
    public init() {}
}

/// Where a session is shown.
public enum AgentPlace: Equatable, Sendable { case window, beside }

/// What the user can do there. Each returns at once; the state says what came of it.
@MainActor
public protocol AgentsActions: AnyObject {
    func reload()
    /// The computers alone, for a screen that waits for one to check in.
    func readComputers()
    /// The sessions whose cards the chat on screen shows: their state and asks are kept, and `answer`
    /// takes their asks without the session being followed.
    func watch(_ refs: Set<AgentRef>)
    /// Nil closes the one in that place. A session is followed in one place at a time.
    func open(_ ref: AgentRef?, in place: AgentPlace)
    /// False when it was not taken: the draft stays. `/name …` runs a slash command of the engine.
    func send(_ text: String, to ref: AgentRef) -> Bool
    /// Sends again a message that did not get through: `message` is the id of the one shown.
    func retry(_ message: String, of ref: AgentRef)
    func withdraw(_ queued: String, of ref: AgentRef)
    /// Runs the command that waits (`commandToConfirm.id`), and does not ask about it again until
    /// it changes.
    func confirmCommand(_ message: String, of ref: AgentRef)
    /// Forgets the command that waits; what was typed is given back for the draft.
    func cancelCommand(_ message: String, of ref: AgentRef) -> String?
    func stop(_ ref: AgentRef)
    func loadEarlier(_ ref: AgentRef)
    /// `ask` and `action` are the ids the block shows, `values` those of its fields.
    func answer(_ ask: String, action: String, values: [String: [String]], of ref: AgentRef)
    func setPermissions(_ permissions: AgentPermissions, of ref: AgentRef)
    func setMode(_ id: String, of ref: AgentRef)
    /// Ends the turn and then sends. False when it was not taken.
    func stopAndSend(_ text: String, to ref: AgentRef) -> Bool
    func compact(_ ref: AgentRef)
    /// Back to just before the user's message; nil takes the last undo back.
    func undo(_ message: String?, of ref: AgentRef)
    /// Back to just before the user's message, which is then sent again.
    func tryAgain(_ message: String, text: String, of ref: AgentRef)
    func loadCommands(_ ref: AgentRef)
    func setModel(_ id: String, of ref: AgentRef)
    func setEffort(_ effort: String?, of ref: AgentRef)
    func attach(_ files: [URL], temporary: Bool, to ref: AgentRef)
    func removeAttachment(_ id: String, of ref: AgentRef)
    func rename(_ ref: AgentRef, to title: String)
    func delete(_ ref: AgentRef)
    /// Takes the session out of its chat for good: it is not deleted with it.
    func keepAsOwn(_ ref: AgentRef)
    /// Nil closes the panel.
    func showChanges(_ scope: AgentChanges.Scope?)
    func beginStart(computer: String?, folder: String?)
    func updateStart(_ change: (inout AgentStart) -> Void)
    func cancelStart()
    /// Makes the session, sends `text` when there is any, and opens it in the window.
    func start(_ text: String)
    func dismissNotice()
}
#endif
