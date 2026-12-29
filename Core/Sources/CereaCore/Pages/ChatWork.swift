#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Where a helper or a task stands in the chat's list: in view, or in a fold that is closed at first.
public enum WorkFold: Sendable, Equatable {
    case open, completed, archived

    /// Archiving wins. Only what finished well is put away: a failed, stopped or interrupted one stays in view.
    public static func of(state: String, archived: Bool?) -> WorkFold {
        if archived == true { return .archived }
        return state == "done" || state == "completed" ? .completed : .open
    }
}

/// The helpers and background tasks of one chat.
@MainActor
@Observable
public final class ChatWorkModel {
    public private(set) var subAgents: [SubAgent] = []
    public private(set) var tasks: [BackgroundTask] = []
    public private(set) var phase = ListPhase.loading
    /// Ids an action is under way for.
    public private(set) var busy: Set<String> = []
    public var problem: LiveProblem?
    public let conversation: String
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var reads = 0

    public init(_ context: PageContext, conversation: String) {
        self.context = context; self.conversation = conversation
    }

    public var list: ChatWorkList { ChatWorkList(subAgents: subAgents, tasks: tasks) }
    public var running: Bool {
        tasks.contains { $0.state.known == .running } || subAgents.contains { $0.status == "running" }
    }

    public func load() async {
        reads += 1
        let read = reads
        if case .failed = phase { phase = .loading }
        let client = context.client, id = conversation
        let answer = await context.attempt {
            var agents: [SubAgent] = [], tasks: [BackgroundTask] = []
            var cursor: String?
            for _ in 0..<10 {
                let page = try await client.subAgents(conversation: id, cursor: cursor, limit: 100)
                agents += page.items
                cursor = page.nextCursor
                if cursor == nil { break }
            }
            cursor = nil
            for _ in 0..<10 {
                let page = try await client.tasks(conversation: id, cursor: cursor, limit: 100)
                tasks += page.items
                cursor = page.nextCursor
                if cursor == nil { break }
            }
            return (agents, tasks)
        }
        // A read that was given up says nothing of the server.
        guard read == reads, !Task.isCancelled, let answer else { return }
        switch answer {
        case .success(let (agents, found)):
            // Newest first, as the web lists them. One moved to the background is its task.
            let moved = Set(found.compactMap(\.movedFrom))
            subAgents = agents.filter { !moved.contains($0.uuid) && $0.status != "background" }.reversed()
            tasks = found.reversed()
            phase = .loaded
        case .failure(let failure):
            if phase == .loaded { problem = failure } else { phase = .failed(failure) }
        }
    }

    public func stop(task id: String) async {
        await act(id) { client, conversation in _ = try await client.cancel(task: id, conversation: conversation) }
    }

    public func toBackground(subAgent uuid: String) async {
        await act(uuid) { client, conversation in try await client.sendToBackground(subAgent: uuid, conversation: conversation) }
    }

    public func setArchived(task id: String, _ archived: Bool) async {
        await act(id) { client, conversation in _ = try await client.setArchived(task: id, conversation: conversation, archived) }
    }

    public func setArchived(subAgent uuid: String, _ archived: Bool) async {
        await act(uuid) { client, conversation in try await client.setArchived(subAgent: uuid, conversation: conversation, archived) }
    }

    public func delete(task id: String) async {
        await act(id) { client, conversation in try await client.delete(task: id, conversation: conversation) }
    }

    public func delete(subAgent uuid: String) async {
        await act(uuid) { client, conversation in try await client.delete(subAgent: uuid, conversation: conversation) }
    }

    private func act(_ id: String, _ body: @escaping @Sendable (CereaClient, String) async throws -> Void) async {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        problem = nil
        let client = context.client, conversation = conversation
        let answer = await context.attempt { try await body(client, conversation) }
        busy.remove(id)
        if case .failure(let failure)? = answer { problem = failure }
        if answer != nil { await load() }
    }
}

/// What a sub-agent or a background task did: the same view shows both.
@MainActor
@Observable
public final class WorkTranscriptModel {
    public enum Subject: Hashable, Sendable {
        case subAgent(String)
        case task(String)
    }

    public private(set) var title = ""
    public private(set) var model: String?
    /// `running`, `waiting`, `needs_user`, `done`, `failed` and so on, as the server says.
    public private(set) var state = ""
    public private(set) var entries: [TranscriptEntry] = []
    public private(set) var result: String?
    public private(set) var error: String?
    /// Tools a task was refused for want of the user's approval.
    public private(set) var blocked: [String] = []
    /// The server left some of it out.
    public private(set) var truncated = false
    public private(set) var phase = ListPhase.loading
    public let subject: Subject
    public let conversation: String
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var updated: String?

    /// Entries read at most: a very long run is shown from its start to here.
    static let most = 2000

    public init(_ context: PageContext, conversation: String, subject: Subject) {
        self.context = context; self.conversation = conversation; self.subject = subject
    }

    public var running: Bool { ["running", "waiting"].contains(state) }

    public func load() async {
        if case .failed = phase { phase = .loading }
        let client = context.client, id = conversation, subject = subject, since = updated
        let answer: Result<Read, LiveProblem>? = await context.attempt {
            var entries: [TranscriptEntry] = []
            var cursor: String?
            var read = Read()
            repeat {
                switch subject {
                case .subAgent(let uuid):
                    let detail = try await client.subAgent(conversation: id, uuid: uuid, cursor: cursor, limit: 500,
                                                           since: cursor == nil ? since : nil)
                    read.title = detail.subAgent.title
                    read.model = detail.subAgent.model
                    read.state = detail.subAgent.status
                    read.truncated = detail.subAgent.truncated == true
                    read.updated = detail.subAgent.updatedAt
                    if detail.unchanged == true { read.unchanged = true; return read }
                    entries += detail.transcript.items
                    cursor = detail.transcript.nextCursor
                case .task(let task):
                    let detail = try await client.task(conversation: id, task: task, cursor: cursor, limit: 100)
                    read.title = detail.task.title
                    read.state = detail.task.state.raw
                    read.blocked = detail.task.blocked ?? []
                    read.result = detail.result
                    read.error = detail.error
                    entries += detail.transcript.items
                    cursor = detail.transcript.nextCursor
                }
            } while cursor != nil && entries.count < Self.most
            read.truncated = read.truncated || cursor != nil
            read.entries = entries
            return read
        }
        guard let answer else { return }
        switch answer {
        case .success(let read):
            (title, model, state, truncated) = (read.title, read.model, read.state, read.truncated)
            // Read again from the start next time unless it has ended.
            updated = running ? nil : read.updated
            if !read.unchanged {
                (entries, result, error, blocked) = (read.entries, read.result, read.error, read.blocked)
            }
            phase = .loaded
        case .failure(let problem):
            if phase != .loaded { phase = .failed(problem) }
        }
    }

    private struct Read: Sendable {
        var title = "", state = ""
        var model: String?
        var entries: [TranscriptEntry] = []
        var result: String?, error: String?
        var blocked: [String] = []
        var truncated = false, unchanged = false
        var updated: String?
    }
}
#endif
