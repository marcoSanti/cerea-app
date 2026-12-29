#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A project's page: its chats, its settings, its members and linked knowledge bases.
@MainActor
@Observable
public final class ProjectModel {
    public let id: String
    public private(set) var name: String
    /// Nil on a server that has no project pages.
    public private(set) var detail: ProjectDetail?
    public private(set) var phase = ListPhase.loading
    public let chats: ListModel<ConversationSummary>

    /// What the form holds; `saved` is what the server has.
    public var draft = ProjectDraft()
    public private(set) var saved = ProjectDraft()
    /// Something is on its way: saving, linking, sharing, deleting, starting a chat.
    public private(set) var busy = false
    public var problem: LiveProblem?

    public private(set) var knowledgeBases: [LinkableKnowledgeBase] = []
    /// The groups offered when sharing. The `id` is the group's name, which is what a share names.
    public private(set) var groups: [BillingAccount] = []
    /// It was deleted here.
    public private(set) var deleted = false

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var fixed = false
    /// Raised by each change the server took, so that a read that was on its way then is not taken.
    @ObservationIgnored private var writes = 0
    /// Kept over a retry of "New Chat" so that one chat is made.
    @ObservationIgnored private var chatKey = UUID().uuidString

    public init(_ context: PageContext, id: String, name: String = "") {
        self.context = context
        self.id = id
        self.name = name
        let client = context.client
        chats = ListModel(context) { try await client.conversations(cursor: $0, projectID: id) }
    }

    public var canManage: Bool { context.revision >= 2 }
    public var owner: Bool { detail?.permissions?.change == true }
    public var canShare: Bool { detail?.permissions?.share == true }
    public var canDelete: Bool { detail?.permissions?.delete == true }
    public var canAddFiles: Bool { detail?.permissions?.addFiles == true }
    public var canAddNotes: Bool { detail?.permissions?.addNotes == true }
    public var dirty: Bool { draft != saved }
    public var hasKnowledge: Bool { context.has("knowledge") }
    public var hasNotes: Bool { context.has("memory") }
    public var hasWebSearch: Bool { context.has("webSearch") }

    public func load() async {
        guard !fixed else { return }
        async let listed: Void = chats.load()
        if canManage {
            await read()
        } else {
            let answer = await context.attempt { [client = context.client] in try await client.projects() }
            if case .success(let page)? = answer, let found = page.items.first(where: { $0.id == id }) { name = found.name }
            phase = .loaded
        }
        await listed
    }

    private func read() async {
        let before = writes
        let answer = await context.attempt { [client = context.client, id] in try await client.project(id) }
        switch answer {
        case .success(let found):
            if before == writes { apply(found) }
            phase = .loaded
            await readChoices()
        case .failure(let error):
            if detail == nil { phase = .failed(error) } else if error == .gone { detail = nil; phase = .failed(error) }
        case nil: break
        }
    }

    private func apply(_ found: ProjectDetail) {
        let new = ProjectDraft(found, webSearchDefault: context.webSearchDefault)
        if loaded { draft.follow(new, from: saved) } else { draft = new; loaded = true }
        saved = new
        detail = found
        name = found.name
    }

    /// What the pickers offer; a failure leaves them empty.
    private func readChoices() async {
        guard owner else { return }
        if hasKnowledge {
            var out: [LinkableKnowledgeBase] = []
            var cursor: String?
            for _ in 0..<10 {
                let answer = await context.attempt { [client = context.client, cursor] in
                    try await client.linkableKnowledgeBases(cursor: cursor)
                }
                guard case .success(let page)? = answer else { break }
                out += page.items.filter { $0.project == nil }
                cursor = page.nextCursor
                if cursor == nil { break }
            }
            knowledgeBases = out
        }
        if canShare, case .success(let found)? = await context.attempt({ [context] in
            try await context.all { try await context.client.billingAccounts(cursor: $0) }
        }) {
            groups = found
        }
    }

    // MARK: The form

    public func discard() { draft = saved; problem = nil }

    public func save() async {
        guard owner, dirty, draft.valid else { return }
        // What is typed while it is on its way stays.
        let sent = draft
        await change(draft.patch(since: saved)) { $0.saved = sent }
    }

    private func change(_ patch: ProjectPatch, sent: ((ProjectModel) -> Void)? = nil) async {
        guard !busy, !patch.isEmpty else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let answer = await context.attempt { [client = context.client, id] in try await client.change(project: id, patch) }
        switch answer {
        case .success(let found):
            writes += 1
            sent?(self)
            apply(found)
            await context.projectsChanged()
        case .failure(let error): problem = error
        case nil: break
        }
    }

    // MARK: Linked knowledge bases, changed at once

    public var linkedIDs: [String] { detail?.knowledgeBaseIds ?? [] }
    public var unlinked: [LinkableKnowledgeBase] { knowledgeBases.filter { !linkedIDs.contains($0.id) } }

    public func link(_ knowledgeBase: String) async {
        guard owner, !linkedIDs.contains(knowledgeBase) else { return }
        var patch = ProjectPatch()
        patch.setKnowledgeBases(linkedIDs + [knowledgeBase])
        await change(patch)
    }

    public func unlink(_ knowledgeBase: String) async {
        guard owner else { return }
        var patch = ProjectPatch()
        patch.setKnowledgeBases(linkedIDs.filter { $0 != knowledgeBase })
        await change(patch)
    }

    // MARK: Members

    /// True when added, so the field can be emptied.
    public func share(kind: String, _ principal: String) async -> Bool {
        let principal = principal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canShare, !principal.isEmpty, !busy else { return false }
        busy = true
        defer { busy = false }
        problem = nil
        let member = ProjectDetail.Member(kind: kind, principal: principal)
        let answer = await context.attempt { [client = context.client, id] in try await client.addMember(member, project: id) }
        switch answer {
        case .success:
            await read()
            await context.projectsChanged()
            return true
        case .failure(let error): problem = error
        case nil: break
        }
        return false
    }

    public func unshare(_ member: ProjectDetail.Member) async {
        guard canShare, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let answer = await context.attempt { [client = context.client, id] in try await client.removeMember(member, project: id) }
        switch answer {
        case .success(let found):
            writes += 1
            apply(found)
            await context.projectsChanged()
        case .failure(let error): problem = error
        case nil: break
        }
    }

    // MARK: Deleting and new chats

    public func delete(keepChats: Bool, sessions: SessionsDecision = .nothing) async {
        guard canDelete, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        // Kept chats keep their sessions.
        let sessions = keepChats ? .nothing : sessions
        let outcome = await context.deleting(sessions, going: sessions.going(projects: [id])) { [client = context.client, id] in
            try await client.delete(project: id, keepConversations: keepChats, agents: sessions.agents)
        }
        switch outcome {
        case .done:
            deleted = true
            context.forgetProject(id)
            await context.projectsChanged()
        case .failed(let error): problem = error
        case .cancelled: break
        }
    }

    /// The id of a new chat in this project, to be opened.
    public func newChat() async -> String? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        problem = nil
        switch await context.newChat(in: id, key: chatKey) {
        case .success(let chat):
            chatKey = UUID().uuidString
            return chat
        case .failure(let error): problem = error
        }
        return nil
    }

    #if DEBUG
    /// Filled by hand, for pictures.
    public func fill(_ detail: ProjectDetail?, name: String, chats rows: [ConversationSummary],
                     knowledgeBases: [LinkableKnowledgeBase] = [], phase: ListPhase = .loaded) {
        if let detail { apply(detail) }
        self.name = name
        self.knowledgeBases = knowledgeBases
        chats.fill(rows)
        fixed = true
        self.phase = phase
    }
    #endif
}
#endif
