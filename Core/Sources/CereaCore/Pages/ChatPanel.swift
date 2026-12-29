// What "In This Chat" lists beside what was made: which sessions, what is folded away, and what the
// button says of work that goes on. Laid out as the web interface's panel.
import Foundation

/// A coding-agent session this chat started or prompted, as its messages record it.
public struct ChatStartedSession: Equatable, Sendable, Identifiable {
    public var ref: AgentRef
    public var title: String
    /// The computer's name and the folder's, as they were then; empty when not said.
    public var computer: String
    public var folder: String
    /// When the chat last started or prompted it, as the server writes it; empty when not said.
    public var at: String
    public var id: AgentRef { ref }

    public init(ref: AgentRef, title: String, computer: String = "", folder: String = "", at: String = "") {
        self.ref = ref; self.title = title; self.computer = computer; self.folder = folder; self.at = at
    }

    /// One row for each session, the one asked last first. One the chat deleted has none, and being
    /// told that one ended is not asking it again.
    public static func collect(_ messages: [Message]) -> [ChatStartedSession] {
        collect(messages) { $0.updates.compactMap(\.agentSession) }
    }

    /// `updates`: what a message records of sessions, for one that keeps it from one time to the next.
    static func collect(_ messages: [Message], updates: (Message) -> [AgentSessionUpdate]) -> [ChatStartedSession] {
        var found: [AgentRef: (row: ChatStartedSession, order: Int)] = [:]
        var order = 0
        for message in messages {
            for session in updates(message) {
                let ref = AgentRef(computer: session.deviceId, agent: session.sessionId)
                if session.action == "deleted" { found[ref] = nil; continue }
                let before = found[ref]
                let asked = session.action != "ended" || before == nil
                let title = session.title.isEmpty ? before?.row.title ?? "" : session.title
                order += 1
                let row = ChatStartedSession(
                    ref: ref, title: title,
                    computer: session.labels?.device ?? before?.row.computer ?? "",
                    folder: session.labels?.workspace ?? before?.row.folder ?? "",
                    at: asked ? message.updatedAt ?? message.createdAt ?? "" : before?.row.at ?? "")
                found[ref] = (row, asked ? order : before?.order ?? order)
            }
        }
        return found.values.sorted { $0.row.at != $1.row.at ? $0.row.at > $1.row.at : $0.order > $1.order }.map(\.row)
    }
}

// The rest is the engine's, which iOS does not have; what `LiveState` holds is above.
#if os(macOS) || os(Linux)
/// The helpers and background tasks of a chat.
public struct ChatWorkList: Equatable, Sendable {
    public var subAgents: [SubAgent]
    public var tasks: [BackgroundTask]
    public init(subAgents: [SubAgent] = [], tasks: [BackgroundTask] = []) {
        self.subAgents = subAgents; self.tasks = tasks
    }
}

/// A row of the list that a question can be open about.
public enum ChatPanelRow: Hashable, Sendable {
    case helper(String), task(String), session(AgentRef)
}

/// The rows in view and those of the two folds.
public struct ChatPanelLists: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public var subAgents: [SubAgent] = []
        public var tasks: [BackgroundTask] = []
        public var sessions: [ChatStartedSession] = []
        public var count: Int { subAgents.count + tasks.count + sessions.count }
        public var isEmpty: Bool { count == 0 }
    }

    public var open = Part()
    public var completed = Part()
    public var archived = Part()
    public var isEmpty: Bool { open.isEmpty && completed.isEmpty && archived.isEmpty }

    /// `finished`: sessions that are done for now (`AgentChatSession.finished`). `gone`: those their
    /// computer no longer has, which are not listed. `asked`: a row with its delete question open
    /// stays in the part it was asked in, as moving it would close the question.
    public init(_ work: ChatWorkList = ChatWorkList(), sessions: [ChatStartedSession] = [],
                finished: Set<AgentRef> = [], gone: Set<AgentRef> = [],
                asked: (row: ChatPanelRow, fold: WorkFold)? = nil) {
        func place(_ row: ChatPanelRow, _ fold: WorkFold) -> WorkFold {
            if let asked, asked.row == row { return asked.fold }
            return fold
        }
        for agent in work.subAgents {
            let fold = place(.helper(agent.uuid), WorkFold.of(state: agent.status, archived: agent.archived))
            self[fold].subAgents.append(agent)
        }
        for task in work.tasks {
            let fold = place(.task(task.id), WorkFold.of(state: task.state.raw, archived: task.archived))
            self[fold].tasks.append(task)
        }
        for session in sessions where !gone.contains(session.ref) {
            let fold = place(.session(session.ref), finished.contains(session.ref) ? .completed : .open)
            self[fold].sessions.append(session)
        }
    }

    public subscript(fold: WorkFold) -> Part {
        get {
            switch fold {
            case .open: open
            case .completed: completed
            case .archived: archived
            }
        }
        set {
            switch fold {
            case .open: open = newValue
            case .completed: completed = newValue
            case .archived: archived = newValue
            }
        }
    }

    public func fold(of row: ChatPanelRow) -> WorkFold {
        func holds(_ part: Part) -> Bool {
            switch row {
            case .helper(let id): part.subAgents.contains { $0.uuid == id }
            case .task(let id): part.tasks.contains { $0.id == id }
            case .session(let ref): part.sessions.contains { $0.ref == ref }
            }
        }
        if holds(completed) { return .completed }
        return holds(archived) ? .archived : .open
    }
}

/// How much of a chat works or waits for the user, for the button that opens the list.
public struct ChatActivity: Equatable, Sendable {
    public var working: Int
    public var needsYou: Int
    public var isQuiet: Bool { working == 0 && needsYou == 0 }

    /// `own`: the reply, its helpers, background tasks and open questions. `sessions`: how those of
    /// the chat's cards stand. `mark`: the strongest of all the sessions the chat owns, which also
    /// knows of those whose card is not loaded.
    public init(own: LiveChatWork = LiveChatWork(), sessions: [AgentChatSession.State] = [],
                mark: AgentRow.Mark = .none) {
        let busy = sessions.filter { $0 == .working }.count
        let asking = sessions.filter { $0 == .needsYou }.count
        working = own.working + max(busy, mark == .working ? 1 : 0)
        needsYou = own.needsYou + max(asking, mark == .needsYou ? 1 : 0)
    }
}
#endif
