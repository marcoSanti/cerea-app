import Foundation

// What `ChatEngine` shows, as plain values. No server types and no words of the app's: the app
// maps these to its screens one to one and words the codes.

public enum LivePhase: Equatable, Sendable {
    case setup(LiveSetup)
    case signingIn(server: String)
    case signedIn
}

public struct LiveSetup: Equatable, Sendable {
    public var address = ""
    public var checking = false
    public var problem: LiveSetupProblem? = nil
    /// An account is signed in: the screen can be left again.
    public var canReturn = false
    /// The server's certificate, to be trusted or not.
    public var certificate: LiveCertificate? = nil
    public init(address: String = "", checking: Bool = false, problem: LiveSetupProblem? = nil) {
        self.address = address; self.checking = checking; self.problem = problem
    }
}

public enum LiveSetupProblem: Equatable, Sendable {
    case invalidAddress, unreachable, notCerea, needsUpdate, insecure, badCertificate
    /// The server calls itself by another address.
    case otherAddress
    case signInRefused, signInTimedOut, signInFailed, storage
    case signInEnded
    /// Another account signed in; nothing was replaced. `switchAccount` takes it.
    case otherAccount
    /// Signed out here; the server could not be told.
    case removedHereOnly
    /// The sign-in could not be removed from this device.
    case signOutFailed
}

public struct LiveCertificate: Equatable, Sendable {
    public var host: String
    public var port: Int
    /// SHA-256 in hex.
    public var fingerprint: String
    /// The one trusted before, when this is another.
    public var previous: String? = nil
    /// Why the system refused it.
    public var fault = ServerTrust.Fault.other
}

public enum LiveConnection: Equatable, Sendable { case online, connecting, offline }

public struct LiveAccount: Equatable, Sendable {
    public var name = ""
    public var server = ""
    public var email = ""
    /// The operator's own line under the message box; nil: the app's.
    public var caveat: String? = nil
    public init(name: String = "", server: String = "", email: String = "") {
        self.name = name; self.server = server; self.email = email
    }
}

public enum LiveListPhase: Equatable, Sendable { case loading, loaded, failed }

public struct LiveProject: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
}

public struct LiveChatRow: Identifiable, Equatable, Sendable {
    public enum Mark: Equatable, Sendable { case none, live, waiting }
    public var id: String
    public var title: String
    public var projectID: String?
    public var updated: Date?
    public var mark: Mark = .none
    /// A reply the user has not seen, such as a scheduled run's.
    public var unread = false
    /// The user typed the title: it is not written again.
    public var titleByUser = false
    public var archived = false
}

public struct LiveSidebar: Equatable, Sendable {
    public var phase: LiveListPhase = .loading
    public var projects: [LiveProject] = []
    public var chats: [LiveChatRow] = []
    /// The chat on screen, also one that is archived or on a page not loaded; nil while it isn't read.
    public var open: LiveChatRow? = nil
    /// How many chats wait for the user, listed or not.
    public var waiting = 0
    public var hasMore = false
    /// The older ones could not be read: asked for again with a button.
    public var moreFailed = false
    /// The server's answer to `searchText`; nil while there is no search or no answer yet.
    public var results: [LiveChatRow]? = nil
}

// MARK: Transcript

public enum LiveTranscriptPhase: Equatable, Sendable { case loading, failed, ready }

public struct LiveTranscript: Equatable, Sendable {
    /// The coding-agent sessions this chat started or prompted, the one asked last first.
    public var sessions: [ChatStartedSession] = []
    public var work = LiveChatWork()
    public var phase: LiveTranscriptPhase = .ready
    public var messages: [LiveMessage] = []
    public var hasEarlier = false
    /// The instructions the chat was started with, and its project's name as the chat says it.
    public var instructions: String? = nil
    public var projectName: String? = nil
    public var loadingEarlier = false
    public var earlierFailed = false
    /// The chat these are of; nil for a new one.
    public var chatID: String? = nil
    /// Artifacts and files of the branch.
    public var items = ChatItems()
    /// The last message of the branch that the server has.
    public var leaf: String? = nil
    /// The messages the user wrote on the branch, listed or not.
    public var rail: [RailTick] = []
}

public struct LiveMessage: Identifiable, Equatable, Sendable {
    public enum Role: Equatable, Sendable { case user, assistant }
    public var id: String
    public var role: Role
    public var blocks: [LiveBlock]
    public var time: Date? = nil
    /// The model's name, or its id when the list does not have it.
    public var model: String? = nil
    /// "2 of 3": `index` counts from 1.
    public var branch: (index: Int, count: Int)? {
        branchIndex.map { ($0, branchCount) }
    }
    public var branchIndex: Int? = nil
    public var branchCount = 0
    public var streaming = false
    /// "Try Again" on it is not taken now: a reply is being written.
    public var retryBlocked = false
    /// Of a reply: tokens, speed and cost, and what a router chose.
    public var stats: TurnStats? = nil
    public var route: Route? = nil
    /// Of a user's message: spoken, not typed.
    public var dictated = false
    /// What wrote a user's message when the user did not type it: `schedule` or `wake`.
    public var origin: String? = nil

    public init(id: String, role: Role, blocks: [LiveBlock]) {
        self.id = id; self.role = role; self.blocks = blocks
    }
}

public enum LiveNote: Equatable, Sendable {
    /// The automatic reviewer is deciding on an action: nothing is asked of the user yet.
    case reviewing
    /// The model's provider did not answer and is being tried again.
    case retrying(attempt: Int, reason: String, next: Date?)
}

public enum LiveRun: Equatable, Sendable { case running, waiting, done, failed }

public enum LiveBlock: Equatable, Sendable {
    case markdown(String)
    case reasoning(text: String, running: Bool)
    case tool(LiveTool)
    /// A tool's page, under its row.
    case app(LiveApp)
    case images([LiveFile])
    case files([LiveFile])
    case subAgent(LiveSubAgent)
    case task(LiveTask)
    #if !os(iOS)
    /// A file an agent showed, where its call's row would be.
    case shown(PresentedFile)
    #endif
    /// Something was stored in, or removed from, what the assistant remembers.
    case memory(MemoryUpdate)
    case artifact(LiveArtifact)
    /// The user edited an artifact here.
    case edited(LiveArtifact)
    /// Earlier messages are being, or were, summarised for the model.
    case compaction(running: Bool, summary: String? = nil)
    /// The reply waits until a time before it goes on.
    case waiting(until: Date, reason: String?)
    case ask(LiveAsk)
    case failure(reason: String, canRetry: Bool)
    /// A quiet line about what is going on.
    case note(LiveNote)
    /// A message that was not sent; "try again" sends it with the same ids.
    case notSent(LiveProblem)
    case stopped
}

public struct LiveTool: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var state: LiveRun
    public var summary: String? = nil
    public var arguments: String? = nil
    public var result: String? = nil
    /// Set for one of Cerea's own tools that the app has words for.
    public var step: ToolStep? = nil
    /// What a web search found, and passages of the knowledge: the result made readable.
    public var hits: [SearchHit] = []
    public var passages: [KnowledgePassage] = []
    /// Of a running call.
    public var progress: LiveProgress? = nil
    /// Calls a code run made through its tools.
    public var nested: [LiveTool] = []
    /// The server keeps more of its input or output than it sent.
    public var truncated = false
    /// Pictures the call returned, which the chat keeps as files.
    public var pictures: [LiveFile] = []
    /// Bytes of a long call that is still being written.
    public var writingBytes: Int? = nil
    /// A helper's step the user or a rule refused.
    public var refused = false
    /// The page its result came with.
    public var app: LiveApp? = nil
}

public struct LiveProgress: Equatable, Sendable {
    public var done: Double
    public var total: Double? = nil
    public var lines: [String] = []

    public init(done: Double, total: Double? = nil, lines: [String] = []) {
        self.done = done; self.total = total; self.lines = lines
    }
}

/// Where a helper stands, as the web says it.
public enum LiveWorkPhase: Equatable, Sendable { case working, waiting, done, failed, stopped, background }

public struct LiveSubAgent: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case delegate, research, browse }
    public var id: String
    public var title: String
    public var state: LiveRun
    public var steps: [LiveTool] = []
    /// Why a browsing stopped.
    public var report: String? = nil
    public var kind: Kind = .delegate
    public var phase: LiveWorkPhase = .done
    public var model: String? = nil
    /// What it does now.
    public var activity: String? = nil
    /// What it found, and why it failed.
    public var answer: String? = nil
    public var failure: String? = nil
    /// Of a browsing: where it browses, the last address, what was left open.
    public var place: String? = nil
    public var lastAddress: String? = nil
    public var leftOpen: String? = nil
}

public struct LiveStep: Equatable, Sendable {
    public enum State: Equatable, Sendable { case pending, running, done, skipped }
    public var label: String
    public var state: State

    public init(label: String, state: State) { self.label = label; self.state = state }
}

public struct LiveTask: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case plan, background, session }
    public var id: String
    public var title: String
    public var state: LiveRun
    public var detail: String? = nil
    public var kind: Kind = .background
    /// Of a plan.
    public var steps: [LiveStep] = []
    /// What a background task came back with, and how it was reported.
    public var result: String? = nil
    public var followUp = false
    public var automatic = false
    /// Of a session card: which session, and what the reply did with it.
    public var session: LiveTaskSession? = nil
}

public struct LiveTaskSession: Equatable, Sendable {
    public var computer: String
    public var workspace: String
    public var agent: String
    /// `started`, `prompted`, `ended` or `deleted`.
    public var action: String
    /// Why the chat will not carry on by itself: `needs-access` or `paused`.
    public var wake: String?
    public init(computer: String, workspace: String, agent: String, action: String, wake: String? = nil) {
        self.computer = computer; self.workspace = workspace; self.agent = agent; self.action = action
        self.wake = wake
    }
}

/// A file or picture of a message.
public struct LiveFile: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mime: String
    public var size: Int? = nil
    /// Nil when the chat no longer keeps it, so it cannot be opened or saved.
    public var ref: FileVersionRef? = nil
    /// A thumbnail, once fetched.
    public var thumbnail: Data? = nil
    public var withheld = false
    /// Of a picture the assistant made: what was asked for, and what it was drawn from.
    public var prompt: String? = nil
    public var revisedPrompt: String? = nil
    /// Of a document sent: how many pages were read, with which reader (`readerFallback`: not the
    /// chosen one), and why none of it could be read (empty: no reason given).
    public var pages: Int? = nil
    public var reader: String? = nil
    public var readerFallback = false
    public var unread: String? = nil
}

public struct LiveArtifact: Identifiable, Equatable, Sendable {
    public var id: String
    public var identifier: String
    /// Which version of the artifact; -1 when the change fits none.
    public var version: Int
    public var title: String
    /// html, svg, code, markdown, react, mermaid, table or slides; a new one as it came.
    public var kind: String
    public var language: String? = nil
    public var content: String
    public var complete = true
}

extension LiveBlock {
    var offersRetry: Bool {
        switch self {
        case .failure(_, let canRetry): canRetry
        case .notSent: true
        default: false
        }
    }
}

public enum LiveAnswer: Equatable, Sendable { case allowed, denied, answered, cancelled }
public enum LiveAskStatus: Equatable, Sendable { case open, sending, answered(LiveAnswer), expired }

public struct LiveAction: Identifiable, Equatable, Sendable {
    public enum Role: Equatable, Sendable { case deny, allow, primary }
    public var id: String
    public var label: String
    public var help: String? = nil
    public var role: Role
}

extension LiveAction {
    public init(id: String, label: String, role: Role) { self.init(id: id, label: label, help: nil, role: role) }
}

public struct LiveOption: Equatable, Sendable {
    public var value: String
    public var label: String
    public var description: String? = nil
}

public struct LiveField: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text
        case number(integer: Bool)
        case toggle
        /// `other`: the label of a choice to type one's own value.
        case choice(options: [LiveOption], multiple: Bool, other: String?)
    }
    public var id: String
    public var label: String
    public var description: String? = nil
    public var kind: Kind
    public var required = true
    public var initial: [String] = []
    public var limits = AnswerLimits()
}

/// One value a form was answered with.
public struct LiveReply: Equatable, Sendable {
    public var label: String
    public var text: String = ""
    /// A yes or no, which the app words itself.
    public var flag: Bool? = nil
}

/// What saying yes lets happen, or (not `warns`) only where the ask comes from.
public struct LiveRisk: Equatable, Sendable {
    public var label: String
    public var warns: Bool
    public init(_ label: String, warns: Bool = true) { self.label = label; self.warns = warns }
}

/// An approval or a question, with every field the server gives.
public struct LiveAsk: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var askedBy: String? = nil
    public var server: String? = nil
    public var tool: String? = nil
    public var notes: [String] = []
    public var facts: [[String]] = []
    public var risks: [LiveRisk] = []
    public var message: String? = nil
    public var arguments: String? = nil
    /// The label of the "always" this offers, and what it would let through from now on.
    public var always: String? = nil
    public var covers: [String] = []
    public var url: String? = nil
    public var picture: Data? = nil
    public var fields: [LiveField] = []
    public var actions: [LiveAction] = []
    public var expires: Date? = nil
    public var status: LiveAskStatus = .open
    /// The model's own questions are asked one at a time.
    public var stepped = false
    /// What an answered form was filled in with.
    public var replies: [LiveReply] = []
}

extension LiveAsk {
    public init(id: String, title: String) { self.init(id: id, title: title, askedBy: nil) }

    /// Who asks, when the title does not already name it.
    public var source: String? {
        (askedBy ?? server ?? tool).flatMap { title.localizedCaseInsensitiveContains($0) ? nil : $0 }
    }
}

// MARK: Composer

public struct LiveModel: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var detail = ""
    public var efforts: [String] = []
    /// One of the user's own assistants: the model it runs on.
    public var base: String? = nil
    /// Runs on the user's own key at a provider.
    public var ownKey = false
    public var images = false
    public var tools = false
}

public struct LiveConnector: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var on: Bool
    public var needsSignIn = false
    public var locked = false
}

public struct LiveAttachment: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int
    public var thumbnail: Data? = nil
    /// Bytes sent so far; nil once it is ready to send.
    public var sent: Int? = 0
    public var failed: LiveProblem? = nil
}

/// A message that waits for the reply to end, shown above the box.
public struct LiveWaiting: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var files: Int
    /// On its way, or being sent or taken back: it cannot be changed now.
    public var busy: Bool
    /// The server has not said that it has it: it is sent again until it does.
    public var unconfirmed: Bool
    /// The reply waits for the user's approval or answer.
    public var paused = false
    public init(id: String, text: String, files: Int = 0, busy: Bool = false, unconfirmed: Bool = false) {
        self.id = id; self.text = text; self.files = files; self.busy = busy; self.unconfirmed = unconfirmed
    }
}

public struct LiveComposer: Equatable, Sendable {
    public var waiting: [LiveWaiting] = []
    /// A reply runs and a message can be sent to wait for it.
    public var canQueue = false
    public var models: [LiveModel] = []
    public var modelID: String? = nil
    public var effort: String? = nil
    public var connectors: [LiveConnector] = []
    public var attachments: [LiveAttachment] = []
    /// A reply of this chat is being written: the button stops it.
    public var streaming = false
    public var choices = LiveChoices()
    /// The open chat's model is not one of the list any more.
    public var modelGone = false
    /// The list was read and holds no model.
    public var noModels = false
}

/// What the message box offers besides the model, for the open chat or the one not yet started.
public struct LiveChoices: Equatable, Sendable {
    public struct Base: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    /// The assistant asks before it acts, in this chat.
    public var asks = true
    /// What new chats start with.
    public var newChatsAsk = true
    /// "Allow" is decided by a reviewer on this server.
    public var reviewer = false
    /// Nil: the server has no web search.
    public var webSearch: Bool? = nil
    /// The server has knowledge bases and can list them.
    public var knowledgeOffered = false
    public var knowledge: [Base] = []
    /// The thinking level was chosen for this chat, so it can go back to the default.
    public var effortChosen = false
    public var canTranscribe = false
    public var canAudio = false
    public var canImage = false

    public init() {}
}

// MARK: Problems

/// Why something the user asked for did not happen. The app words it.
public enum LiveProblem: Equatable, Sendable {
    case offline, replyRunning, tooLarge, unsupportedFile, rateLimited, limitReached, gone, fileWithheld
    case alreadyAnswered, modelGone, chatChanged
    /// Files of a message that was taken back could not be put into the box again.
    case filesNotKept
    /// "Stop and send" did not send: the message is in the box of its chat.
    case keptInBox
    case signedOut
    /// Of an agent session: the permissions chosen for it were not taken.
    case permissionsNotSet
    /// Of an agent session: its computer has no permissions setting. Sending again sends anyway.
    case noPermissionsSetting
    /// The server's words for the user.
    case server(String)
    case other
}

/// A short message over the window.
public struct LiveNotice: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        case rename, move, delete, answer, stop, open, download, attach, model, connector, search, chatDeleted
        case archive, retitle
        case setting, dictation
        /// A message that waited for a reply.
        case waiting
        /// A link's model turned out not to be one the user has.
        case linkedModel
    }
    /// New with each notice.
    public var id: Int
    public var what: What
    public var problem: LiveProblem
}

/// Something that happened while the user was not looking.
public struct LiveNotification: Equatable, Sendable {
    /// `missed` and `noAccess`: a scheduled run that did not happen.
    public enum Kind: Equatable, Sendable { case reply, failed, approval, missed, noAccess }
    public var chatID: String
    public var title: String
    public var kind: Kind
    /// Whose chat it is: a click is ignored for another account.
    public var account = ""
    /// Of an agent session: a click goes to it. `chatID` is then the chat that started it, or empty.
    public var agent: AgentRef? = nil
    /// The name of the schedule it came from. Without a chat or a session, a click goes to the schedules.
    public var schedule: String? = nil
    /// The background task that ended.
    public var task: String? = nil
}

/// Words that did not reach the server, to be put back where they were typed.
public struct UnsentText: Codable, Equatable, Sendable {
    /// Nil: the new chat. An agent session's is `AgentRef.draftKey`.
    public var chatID: String?
    public var text: String
    /// What was put back into that box before it: it goes after those words, else before all.
    public var after: String?
    /// The waiting message the server may hold these words in: it is asked before they go into a box.
    public var messageID: String?
    /// The withdrawal asked for, to ask for the same one again.
    public var take: String?
    public init(chatID: String?, text: String, after: String? = nil, messageID: String? = nil, take: String? = nil) {
        self.chatID = chatID; self.text = text; self.after = after
        self.messageID = messageID; self.take = take
    }
}

/// What of a chat works or waits for the user, as the app already holds it: nothing is asked for it.
public struct LiveChatWork: Equatable, Sendable {
    public var working: Int
    public var needsYou: Int
    public init(working: Int = 0, needsYou: Int = 0) { self.working = working; self.needsYou = needsYou }

    /// `asks` are the approvals and questions that are open: a reply whose question expired has
    /// none, and does not count. A reply at work counts as one, or as many as its helpers.
    public init(tasks: [FeedTask], asks: Set<String>, replying: Bool, helpers: Int) {
        working = tasks.filter { $0.state.known == .running }.count + max(replying ? 1 : 0, helpers)
        needsYou = tasks.filter { $0.state.known == .needs_user }.count + asks.count
    }

    /// `replying`: what the chat itself holds of its reply; `current`: that is all there is to know,
    /// and the feed is not asked. A lost feed still lists what was: neither its replies nor its tasks count.
    init(feed: FeedState, chat: String, asks: Set<String>, replying: Bool, current: Bool, helpers: Int) {
        let told = !current && feed.connected
            && feed.replies.contains { $0.conversationId == chat && $0.state.known != .awaiting_input }
        self.init(tasks: feed.connected ? feed.tasks.filter { $0.conversationId == chat } : [], asks: asks,
                  replying: replying || told, helpers: helpers)
    }
}

public struct LiveState: Equatable, Sendable {
    public var phase: LivePhase = .setup(LiveSetup())
    public var connection: LiveConnection = .online
    public var account = LiveAccount()
    /// Whose data is shown: the app drops what it keeps (drafts) when this changes.
    public var accountKey = ""
    public var sidebar = LiveSidebar()
    /// The chat shown; nil is a new one.
    public var openID: String? = nil
    public var transcript = LiveTranscript()
    public var composer = LiveComposer()
    public var notice: LiveNotice? = nil
}
