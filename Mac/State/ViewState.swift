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
}

struct SidebarState: Equatable {
    var phase: ListPhase = .loaded
    var projects: [ProjectState] = []
    var chats: [ChatRowState] = []
    /// Older chats not listed yet.
    var hasMore = false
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
    /// The chat these are of; nil for a new one.
    var chat: String? = nil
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
    case sources([SourceState])
    case images([ImageState])
    case files([FileState])
    case subAgent(SubAgentState)
    case task(TaskCardState)
    case approval(ApprovalState)
    case question(QuestionState)
    case artifact(ArtifactState)
    case failure(FailureState)
    /// A quiet line such as "Stopped".
    case stopped
    /// A quiet line: earlier messages are being summarised for the assistant, or were.
    case compaction(running: Bool)

    /// What keeps a block's view its own while blocks come and go around it.
    private func key(_ index: Int) -> String {
        switch self {
        case .tool(let tool): "tool/" + tool.id
        case .subAgent(let agent): "agent/" + agent.id
        case .task(let task): "task/" + task.id
        case .approval(let ask): "ask/" + ask.id
        case .question(let ask): "ask/" + ask.id
        case .artifact(let artifact): "artifact/" + artifact.id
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
}

struct ArtifactState: Identifiable, Equatable {
    var id: String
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
}

struct SubAgentState: Identifiable, Equatable {
    var id: String
    var title: String
    var state: RunState
    var steps: [ToolCallState] = []
    var report: String? = nil
    var startsOpen = false
}

struct TaskCardState: Identifiable, Equatable {
    var id: String
    var title: String
    var state: RunState
    var detail: String? = nil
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
enum AskStatus: Equatable { case open, sending, answered(String, denied: Bool = false), expired }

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
}

// MARK: - Composer

struct ModelState: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String = ""
    var efforts: [String] = []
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

    var model: ModelState? { models.first { $0.id == modelID } }
}

struct StarterState: Identifiable, Equatable {
    var id: String
    var title: String
    var symbol: String
    var prompt: String
}

// MARK: - Settings

struct NotificationSettings: Equatable {
    var replies = true
    var approvals = true
    var sessions = false
    var sound = true
    /// Agent sessions can be told apart.
    var hasSessions = true
    /// Turned off for Cerea in System Settings.
    var blocked = false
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
