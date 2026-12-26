import CereaCore
import Foundation

// Everything the screens show, as plain values. Nothing here knows about the server or its API.

// MARK: - App

enum Phase: Equatable {
    case setup(SetupState)
    case signingIn(server: String)
    case signedIn
}

struct SetupState: Equatable {
    var address = ""
    var checking = false
    var problem: SetupProblem? = nil
    /// Set when the server's certificate must be trusted first.
    var certificate: CertificateState? = nil
    /// An account is signed in: the screen can be left.
    var canReturn = false
}

enum SetupProblem: Equatable {
    case invalidAddress, unreachable, notCerea, needsUpdate, insecure
    case signInRefused, signInTimedOut
    case badCertificate, otherAddress, signInFailed, storage, signInEnded, otherAccount
    case removedHereOnly, signOutFailed
}

struct CertificateState: Equatable {
    var host: String
    var fingerprint: String
    var changed: Bool
    /// The one trusted before, when it changed.
    var previous: String? = nil
    var fault = ServerTrust.Fault.unknownIssuer
}

enum Connection: Equatable { case online, connecting, offline }

struct AccountState: Equatable {
    var name: String
    var server: String
    var email: String = ""
    var caveat: String? = nil
}

// MARK: - Sidebar

enum ListPhase: Equatable { case loading, loaded, failed }

struct ProjectState: Identifiable, Equatable {
    var id: String
    var name: String
}

struct ChatRowState: Identifiable, Equatable {
    enum Mark: Equatable { case none, live, waiting }
    var id: String
    var title: String
    var projectID: String? = nil
    var updated: Date? = nil
    var mark: Mark = .none
    var unread = false
    var titleByUser = false
    var archived = false
}

struct SidebarState: Equatable {
    var phase: ListPhase = .loaded
    var projects: [ProjectState] = []
    var chats: [ChatRowState] = []
    /// The chat on screen when the engine knows it, listed or not.
    var open: ChatRowState? = nil
    /// Chats that wait for the user, listed or not; nil where only the listed ones are known.
    var waiting: Int? = nil
    /// Older chats not listed yet.
    var hasMore = false
    var moreFailed = false
    /// The server's answer to a search; nil while there is none.
    var results: [ChatRowState]? = nil
}

// MARK: - Transcript

enum TranscriptPhase: Equatable { case loading, failed, ready }

struct TranscriptState: Equatable {
    var phase: TranscriptPhase = .ready
    var messages: [MessageState] = []
    /// Older messages that are not loaded yet.
    var hasEarlier = false
    var loadingEarlier = false
    var earlierFailed = false
    var instructions: String? = nil
    var projectName: String? = nil
    /// The chat these are of; nil for a new one.
    var chat: String? = nil
    /// The coding-agent sessions the chat started or prompted.
    var sessions: [ChatStartedSession] = []
    /// What of the chat works or waits for the user.
    var work = LiveChatWork()
    /// Artifacts and files of the branch shown.
    var items = ChatItems()
    /// The messages the user wrote on the branch, listed or not.
    var rail: [RailTick] = []
    /// The last message of the branch shown that the server has or is sent.
    var leaf: String? = nil
}

struct MessageState: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant }
    var id: String
    var role: Role
    var blocks: [BlockState]
    var time: Date? = nil
    var model: String? = nil
    var branch: BranchState? = nil
    var streaming = false
    /// "Try Again" on it is not taken now: a reply is being written.
    var retryBlocked = false
    var stats: TurnStats? = nil
    var route: Route? = nil
    var dictated = false
    /// `schedule` or `wake` when the user did not type it.
    var origin: String? = nil

    /// The written text, without reasoning, tools and cards: what "Copy" takes.
    var text: String {
        var parts: [String] = []
        for block in blocks { if case .markdown(let part) = block { parts.append(part) } }
        return parts.joined(separator: "\n\n")
    }
}

/// "2 of 3": `index` counts from 1.
struct BranchState: Equatable {
    var index: Int
    var count: Int
}

enum BlockState: Equatable {
    case markdown(String)
    case reasoning(ReasoningState)
    case tool(ToolCallState)
    /// A tool's page, under its row.
    case app(LiveApp)
    /// A file a coding agent showed.
    case shown(PresentedFile)
    case sources([SourceState])
    case images([ImageState])
    case files([FileState])
    case subAgent(SubAgentState)
    case task(TaskCardState)
    case memory(MemoryUpdate)
    case approval(ApprovalState)
    case question(QuestionState)
    case artifact(ArtifactState)
    /// The user edited an artifact here.
    case edited(ArtifactState)
    case failure(FailureState)
    /// A quiet line such as "Stopped".
    case stopped
    case note(LiveNote)
    /// A quiet line: earlier messages are being summarised for the assistant, or were.
    case compaction(running: Bool, summary: String? = nil)
    case waiting(until: Date, reason: String?)

    /// What keeps a block's view its own while blocks come and go around it.
    private func key(_ index: Int) -> String {
        switch self {
        case .tool(let tool): "tool/" + tool.id
        case .app(let app): "app/" + app.callID
        case .shown(let file): "shown/" + file.callID
        case .subAgent(let agent): "agent/" + agent.id
        case .task(let task): "task/" + task.id
        case .memory(let memory): "memory/" + memory.uuid
        case .approval(let ask): "ask/" + ask.id
        case .question(let ask): "ask/" + ask.id
        case .artifact(let artifact): "artifact/" + artifact.id
        case .edited(let artifact): "edited/" + artifact.id
        default: "at/\(index)"
        }
    }

    /// The blocks with their keys. Thoughts have no id: they are counted among themselves, so that a
    /// card that comes before one does not close it.
    static func keyed(_ blocks: [BlockState]) -> [(key: String, block: BlockState)] {
        var thoughts = 0
        return blocks.enumerated().map { index, block in
            guard case .reasoning = block else { return (block.key(index), block) }
            thoughts += 1
            return ("reasoning/\(thoughts)", block)
        }
    }
}

struct ReasoningState: Equatable {
    var text: String
    var running = false
    var seconds: Int? = nil
    var startsOpen = false
}

enum RunState: Equatable { case running, waiting, done, failed }

struct ToolCallState: Identifiable, Equatable {
    var id: String
    var name: String
    var state: RunState
    /// What it was about, in a few words.
    var summary: String? = nil
    var arguments: String? = nil
    var result: String? = nil
    var startsOpen = false
    var step: ToolStep? = nil
    var hits: [SearchHit] = []
    var passages: [KnowledgePassage] = []
    var progress: LiveProgress? = nil
    var nested: [ToolCallState] = []
    var truncated = false
    var writingBytes: Int? = nil
    var refused = false
}

struct SourceState: Identifiable, Equatable {
    var id: String
    var title: String
    var url: URL
}

struct ImageState: Identifiable, Equatable {
    var id: String
    var name: String
    var data: Data?
    var available = false
    var prompt: String? = nil
    var revisedPrompt: String? = nil
}

struct ArtifactState: Identifiable, Equatable {
    var id: String
    /// Which artifact of the chat, and which of its versions; -1 when the change fits none.
    var identifier = ""
    var version = -1
    var title: String
    /// html, svg, code, markdown and so on.
    var kind: String
    var language: String? = nil
    var content: String
    var complete = true
}

struct FileState: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String
    /// It can be opened and saved.
    var available = false
    /// Which reader read it, or why it was not read: shown whole, on as many lines as it takes.
    var note: String? = nil
    /// The note says something went otherwise than asked.
    var noteWarns = false
}

struct SubAgentState: Identifiable, Equatable {
    var id: String
    var title: String
    var state: RunState
    var steps: [ToolCallState] = []
    var report: String? = nil
    var startsOpen = false
    var kind: LiveSubAgent.Kind = .delegate
    /// Nil: said by `state`, as for an agent session's.
    var phase: LiveWorkPhase? = nil
    var model: String? = nil
    var activity: String? = nil
    var answer: String? = nil
    var failure: String? = nil
    var place: String? = nil
    var lastAddress: String? = nil
    var leftOpen: String? = nil
}

struct TaskCardState: Identifiable, Equatable {
    var id: String
    var title: String
    var state: RunState
    var detail: String? = nil
    var kind: LiveTask.Kind = .background
    var steps: [LiveStep] = []
    var result: String? = nil
    var followUp = false
    var automatic = false
    var session: LiveTaskSession? = nil
}

struct FailureState: Equatable {
    /// The reason in the user's words, as the server gives it.
    var reason: String
    var canRetry = true
    /// Nil: "The reply failed".
    var title: String? = nil
}

// MARK: - Asks

struct FactState: Equatable {
    var label: String
    var value: String
}

/// What an ask would do. Not every mark is a danger.
struct RiskState: Equatable, ExpressibleByStringLiteral {
    var label: String
    var warns = true

    init(_ label: String, warns: Bool = true) { self.label = label; self.warns = warns }
    init(stringLiteral text: String) { self.init(text) }
}

struct ActionState: Identifiable, Equatable {
    enum Role: Equatable { case deny, allow, primary }
    var id: String
    var label: String
    var help: String? = nil
    var role: Role = .allow
}

/// What became of an ask.
enum AskStatus: Equatable {
    case open, sending, answered(String, denied: Bool = false), expired

    var isAnswered: Bool { if case .answered = self { return true }; return false }
}

struct ApprovalState: Identifiable, Equatable {
    var id: String
    var title: String
    var askedBy: String? = nil
    var notes: [String] = []
    var facts: [FactState] = []
    var risks: [RiskState] = []
    var message: String? = nil
    var arguments: String? = nil
    var url: String? = nil
    var picture: Data? = nil
    var actions: [ActionState]
    var expires: Date? = nil
    var status: AskStatus = .open
}

struct OptionState: Equatable, ExpressibleByStringLiteral {
    var value: String
    var label: String
    var help: String? = nil

    init(value: String, label: String, help: String? = nil) { self.value = value; self.label = label; self.help = help }
    init(stringLiteral text: String) { self.init(value: text, label: text) }
}

struct FieldState: Identifiable, Equatable {
    enum Kind: Equatable {
        case text(placeholder: String)
        case choice(options: [OptionState], multiple: Bool, other: String?)
        case toggle
    }
    var id: String
    var label: String
    var kind: Kind
    var required = true
    var help: String? = nil
    var initial: [String] = []
    var limits = AnswerLimits()
}

struct QuestionState: Identifiable, Equatable {
    var id: String
    var title: String
    var askedBy: String? = nil
    var message: String? = nil
    var url: String? = nil
    var fields: [FieldState] = []
    var actions: [ActionState]
    var status: AskStatus = .open
    var notes: [String] = []
    var facts: [FactState] = []
    var risks: [RiskState] = []
    var arguments: String? = nil
    var expires: Date? = nil
    var picture: Data? = nil
    var stepped = false
}

// MARK: - Composer

struct ModelState: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String = ""
    var efforts: [String] = []
    var base: String? = nil
    var ownKey = false
    var images = false
    var tools = false
}

struct ConnectorState: Identifiable, Equatable {
    var id: String
    var name: String
    var on: Bool
    var needsSignIn = false
    var locked = false
}

struct AttachmentState: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String
    var thumbnail: Data? = nil
    var failed: String? = nil
    /// Still on its way to the server.
    var uploading = false
}

struct ComposerState: Equatable {
    var models: [ModelState] = []
    var modelID: String? = nil
    var effort: String? = nil
    var connectors: [ConnectorState] = []
    var attachments: [AttachmentState] = []
    var streaming = false
    /// Messages that wait for the reply to end.
    var waiting: [LiveWaiting] = []
    /// A reply runs and a message can be sent to wait for it.
    var canQueue = false
    var choices = LiveChoices()
    var modelGone = false
    var noModels = false

    var model: ModelState? { models.first { $0.id == modelID } }
}

struct StarterState: Identifiable, Equatable {
    var id: String
    var title: String
    var symbol: String
    var prompt: String
    /// A whole question, sent at once; otherwise a beginning for the user to finish.
    var send = false
}

// MARK: - Settings

struct NotificationSettings: Equatable {
    var replies = true
    var approvals = true
    var sessions = false
    var scheduledRuns = false
    var backgroundTasks = false
    var sound = true
    /// Agent sessions can be told apart.
    var hasSessions = true
    /// Turned off for Cerea in System Settings.
    var blocked = false
    /// The user wants to be told about something.
    var asked: Bool { replies || approvals || sessions || scheduledRuns || backgroundTasks }
}

/// A short message over the window.
struct NoticeState: Identifiable, Equatable {
    var id: Int
    var text: String
}

struct AboutState: Equatable {
    var version: String
    var project: URL
}
