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
}

public struct LiveSidebar: Equatable, Sendable {
    public var phase: LiveListPhase = .loading
    public var projects: [LiveProject] = []
    public var chats: [LiveChatRow] = []
    public var hasMore = false
    /// The server's answer to `searchText`; nil while there is no search or no answer yet.
    public var results: [LiveChatRow]? = nil
}

// MARK: Transcript

public enum LiveTranscriptPhase: Equatable, Sendable { case loading, failed, ready }

public struct LiveTranscript: Equatable, Sendable {
    public var phase: LiveTranscriptPhase = .ready
    public var messages: [LiveMessage] = []
    public var hasEarlier = false
    public var loadingEarlier = false
    public var earlierFailed = false
    /// The chat these are of; nil for a new one.
    public var chatID: String? = nil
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

    public init(id: String, role: Role, blocks: [LiveBlock]) {
        self.id = id; self.role = role; self.blocks = blocks
    }
}

public enum LiveRun: Equatable, Sendable { case running, waiting, done, failed }

public enum LiveBlock: Equatable, Sendable {
    case markdown(String)
    case reasoning(text: String, running: Bool)
    case tool(LiveTool)
    case images([LiveFile])
    case files([LiveFile])
    case subAgent(LiveSubAgent)
    case task(LiveTask)
    case artifact(LiveArtifact)
    /// Earlier messages are being, or were, summarised for the model.
    case compaction(running: Bool)
    case ask(LiveAsk)
    case failure(reason: String, canRetry: Bool)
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
}

public struct LiveSubAgent: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var state: LiveRun
    public var steps: [LiveTool] = []
    public var report: String? = nil
}

public struct LiveTask: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var state: LiveRun
    public var detail: String? = nil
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
}

public struct LiveArtifact: Identifiable, Equatable, Sendable {
    public var id: String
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
    public var url: String? = nil
    public var picture: Data? = nil
    public var fields: [LiveField] = []
    public var actions: [LiveAction] = []
    public var expires: Date? = nil
    public var status: LiveAskStatus = .open
}

extension LiveAsk {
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

public struct LiveComposer: Equatable, Sendable {
    public var models: [LiveModel] = []
    public var modelID: String? = nil
    public var effort: String? = nil
    public var connectors: [LiveConnector] = []
    public var attachments: [LiveAttachment] = []
    /// A reply of this chat is being written: the button stops it.
    public var streaming = false
}

// MARK: Problems

/// Why something the user asked for did not happen. The app words it.
public enum LiveProblem: Equatable, Sendable {
    case offline, replyRunning, tooLarge, unsupportedFile, rateLimited, limitReached, gone, fileWithheld
    case alreadyAnswered, modelGone, chatChanged
    /// The server's words for the user.
    case server(String)
    case other
}

/// A short message over the window.
public struct LiveNotice: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        case rename, move, delete, answer, stop, open, download, attach, model, connector, search, chatDeleted
    }
    /// New with each notice.
    public var id: Int
    public var what: What
    public var problem: LiveProblem
}

/// Something that happened while the user was not looking.
public struct LiveNotification: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case reply, failed, approval }
    public var chatID: String
    public var title: String
    public var kind: Kind
    /// Whose chat it is: a click is ignored for another account.
    public var account = ""
}

/// Words that did not reach the server, to be put back where they were typed.
public struct UnsentText: Equatable, Sendable {
    /// Nil: the new chat.
    public var chatID: String?
    public var text: String
    public init(chatID: String?, text: String) { self.chatID = chatID; self.text = text }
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
