import CereaCore
import Foundation

// What the screens show of agent sessions: the contract's plain values as they are, and a session
// with its messages as the chats' own view state, so that one renderer draws both.

/// A session of a card in the chat on screen.
struct ChatSessionState: Equatable {
    var state: AgentChatSession.State
    var asks: [BlockState] = []
    /// Done for now: it is folded away in "In This Chat".
    var finished = false
}

/// The session cards of the chat on screen.
struct SessionCards: Equatable {
    /// The last message with a card of each session: that one carries its asks.
    var latest: [AgentRef: String] = [:]
    var deleted: Set<AgentRef> = []

    init() {}
    init(_ messages: [MessageState]) {
        for message in messages {
            for case .task(let task) in message.blocks {
                guard let session = task.session else { continue }
                let ref = AgentRef(computer: session.computer, agent: session.agent)
                latest[ref] = message.id
                if session.action == "deleted" { deleted.insert(ref) }
            }
        }
    }
}

struct AgentsViewState: Equatable {
    var phase = AgentsState.Phase.hidden
    var computers: [AgentComputer] = []
    /// Those for connectors only, and browsers.
    var others: [AgentComputer] = []
    /// Newest first.
    var sessions: [AgentRow] = []
    var subagents: [AgentSubRow] = []
    var chatMarks: [String: AgentRow.Mark] = [:]
    var chatSessions: [AgentRef: ChatSessionState] = [:]
    var start: AgentStart? = nil
    /// Why the new session was not started, in words.
    var startProblem: String? = nil
    var notice: NoticeState? = nil

    var hidden: Bool { phase == .hidden }
    /// Sessions are listed only once the server has said which there are.
    var ready: Bool { phase == .ready }

    func computer(_ id: String) -> AgentComputer? { computers.first { $0.id == id } }

    func row(_ ref: AgentRef) -> AgentRow? { sessions.first { $0.id == ref } }
}

/// What the menus and the sidebar need of a session on screen: it changes seldom, its words often.
struct SessionHead: Equatable {
    var ref: AgentRef
    var parent: AgentRef?
    var chatID: String?
    var title: String
    var busy: Bool

    init(_ session: SessionState) {
        ref = session.ref
        parent = session.parent
        chatID = session.chatID
        title = session.title
        busy = session.busy
    }

    var readOnly: Bool { parent != nil }
    /// The session itself, or the one a sub-agent belongs to.
    var top: AgentRef { parent ?? ref }
}

struct SessionState: Equatable {
    var ref: AgentRef
    var title = ""
    var computer = ""
    var folder = ""
    var transcript = TranscriptState(phase: .loading)
    var link = AgentSession.Link.live
    var turn = AgentSession.Turn.idle
    var queued: [AgentQueued] = []
    var plan: [AgentPlanItem] = []
    var contextUsed: Double? = nil
    var tokens: AgentTokens? = nil
    var background: AgentBackground? = nil
    var permissions: AgentPermissions? = nil
    var models: [ModelState] = []
    var modelID: String? = nil
    var effort: String? = nil
    var attachments: [AttachmentState] = []
    var commandToConfirm: AgentCommandConfirm? = nil
    var parent: AgentRef? = nil
    var chatID: String? = nil
    var canKeep = false
    var modes: [AgentChoice] = []
    var modeID: String? = nil
    var workspaceID = ""
    var engineID = ""
    var abilities = SessionAbilities()
    var undone = false
    var staleDeny = false
    var stalePolicy = false
    var startedBy: AgentStarter? = nil
    var usedTokens: Int? = nil
    var maxTokens: Int? = nil
    var commands: [AgentSlash]? = nil

    init(ref: AgentRef) { self.ref = ref }

    var model: ModelState? { models.first { $0.id == modelID } }

    /// A turn is going on: "Stop" ends it.
    var busy: Bool {
        switch turn {
        case .running, .waiting, .retrying: true
        case .idle, .failed: false
        }
    }

    var readOnly: Bool { parent != nil }

    /// Why what is typed can't go now; nil when it can.
    enum Wait: Equatable {
        case offline(computer: String)
        case unconfirmed(computer: String)
        case expired(computer: String)
        case unreachable
    }

    func wait(_ status: AgentComputer.Status?) -> Wait? {
        switch status {
        case .offline: .offline(computer: computer)
        case .unconfirmed: .unconfirmed(computer: computer)
        case .expired: .expired(computer: computer)
        case .online, nil: link == .offline ? .unreachable : nil
        }
    }

    func canSend(_ draft: String, _ status: AgentComputer.Status?) -> Bool {
        !readOnly && phase == .ready && wait(status) == nil
            && attachments.allSatisfy { $0.failed == nil && !$0.uploading }
            // The server takes no message of files alone.
            && !draft.allSatisfy(\.isWhitespace)
    }

    var phase: TranscriptPhase { transcript.phase }

    var draftKey: String { ref.draftKey }
}

// MARK: - Plan

enum PlanSummary {
    /// Done and in all; what was cancelled counts for neither.
    static func count(_ plan: [AgentPlanItem]) -> (done: Int, of: Int) {
        let kept = plan.filter { $0.state != .cancelled }
        return (kept.filter { $0.state == .done }.count, kept.count)
    }

    /// What is being done now, or else comes next.
    static func current(_ plan: [AgentPlanItem]) -> String? {
        (plan.first { $0.state == .running } ?? plan.first { $0.state == .pending })?.text
    }
}

// MARK: - Sidebar

/// A row of the sidebar that can be chosen.
enum SidebarKey: Hashable { case chat(String), session(AgentRef) }

/// The one list of chats and sessions.
enum SidebarEntry: Identifiable, Equatable {
    case chat(ChatRowState)
    case session(AgentRow)

    var id: SidebarKey {
        switch self {
        case .chat(let chat): .chat(chat.id)
        case .session(let row): .session(row.id)
        }
    }

    var updated: Date? {
        switch self {
        case .chat(let chat): chat.updated
        case .session(let row): row.updated
        }
    }
}

enum AgentSidebar {
    /// A session the user started keeps its own row this long after it was last active.
    static let kept: TimeInterval = 30 * 24 * 3600

    /// The sessions with a row of their own: those in no chat, and those at work of an archived one.
    static func listed(_ sessions: [AgentRow], now: Date = Date()) -> [AgentRow] {
        sessions.filter { row in
            row.ownRow && (row.updated.map { now.timeIntervalSince($0) <= kept } ?? true)
        }
    }

    static func entries(chats: [ChatRowState], sessions: [AgentRow], now: Date = Date()) -> [SidebarEntry] {
        chats.map(SidebarEntry.chat) + listed(sessions, now: now).map(SidebarEntry.session)
    }

    static func matching(_ sessions: [AgentRow], _ search: String) -> [AgentRow] {
        sessions.filter { $0.title.localizedStandardContains(search) }
            .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    /// The sessions of a folder of a computer, newest first.
    static func sessions(_ sessions: [AgentRow], computer: String, folder: String) -> [AgentRow] {
        sessions.filter { $0.id.computer == computer && $0.folderID == folder }
    }

    /// The sessions the open "Computers" section shows, top to bottom.
    static func tree(_ computers: [AgentComputer], _ all: [AgentRow], closed: Set<String>,
                     opened: Set<AgentRef>) -> [AgentRef] {
        computers.flatMap { computer -> [AgentRef] in
            guard !closed.contains(computer.id) else { return [] }
            return computer.folders.flatMap { folder -> [AgentRef] in
                guard !closed.contains(computer.id + "/" + folder.id) else { return [] }
                // Sub-agents are not stepped over: the list's selection is their session.
                return AgentNesting.folder(folder.id, computer: computer.id, rows: all, subagents: [], showSubagents: false)
                    .flatMap { node in
                        [node.id] + AgentNesting.visible(node, all: opened.contains(node.id), current: nil).map(\.id)
                    }
            }
        }
    }

    /// The rows as they are shown, for the arrows and "Next Chat". A search shows the chats it
    /// found and then the sessions. One shown twice is stepped over once.
    static func order(projects: [String], open: Set<String>, chats: [ChatRowState], sessions: [AgentRow],
                      tree: [AgentRef], found: (chats: [ChatRowState], sessions: [AgentRow])?,
                      now: Date = Date(), calendar: Calendar = .current) -> [SidebarKey] {
        if let found {
            return found.chats.map { .chat($0.id) } + found.sessions.map { .session($0.id) }
        }
        // A project's chats are in the list too: what its folder shows is stepped over there.
        let groups = DayBucket.group(entries(chats: chats, sessions: sessions, now: now), date: \.updated,
                                     now: now, calendar: calendar)
        let listed: [SidebarKey] = groups.flatMap { $0.items.map(\.id) }
        var seen = Set(listed)
        // "Computers" stands above the list.
        return tree.map(SidebarKey.session).filter { seen.insert($0).inserted } + listed
    }

    /// The one `by` places further, stopping at the ends; from nowhere, the first or the last.
    static func step(_ order: [SidebarKey], from: SidebarKey?, by: Int) -> SidebarKey? {
        guard !order.isEmpty else { return nil }
        guard let from, let i = order.firstIndex(of: from) else { return by > 0 ? order.first : order.last }
        return order[min(max(i + by, 0), order.count - 1)]
    }
}
