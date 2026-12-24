#if os(macOS) || os(Linux)
import Foundation

/// Everything read with one sign-in: thrown away whole when it ends, so nothing of one account can
/// show to another. A task that comes back late finds `closed` and does nothing.
@MainActor
final class Account {
    let session: SignInSession
    let client: CereaClient
    let engine: ChatEngine
    let sender: any MessageSender
    var key = ""
    private(set) var closed = false

    var me: Me?
    var models: [ChatModel] = []
    var customModels: [CustomModel] = []
    var settings: Settings?
    var projects: [Project] = []
    var connectors: [Connector] = []

    let pager: CursorPager<ConversationSummary>
    var rows: [ConversationSummary] = []
    var listPhase = LiveListPhase.loading
    var hasMore = false
    var listRefreshing = false
    var listAgain = false
    var searchText = ""
    var searchResults: [ConversationSummary]?
    var searchTask: Task<Void, Never>?

    var approvals: [Approval] = []
    var approvalsRefreshing = false
    var approvalsAgain = false
    var answering: Set<String> = []
    /// Asks answered in this run, so their cards keep what was asked.
    var answered: [String: Approval] = [:]
    var answers: [String: LiveAnswer] = [:]
    /// Asks the server says are over: a late list does not open them again.
    var closedAsks: Set<String> = []
    private var approvalRetry: Task<Void, Never>?
    private var approvalFailures = 0
    /// Counters for the order of sends and opened chats.
    var sends = 0
    var uses = 0
    /// Downloads under way, by file version.
    var downloading: [String: Task<Bool, Never>] = [:]
    var feed = FeedState()

    var chats: [String: Chat] = [:]
    var openID: String?
    /// The new chat's choices, kept until it is made.
    var draftModel: String?
    var draftEffort: String?
    var draftAttachments: [PendingFile] = []

    let thumbnails: ByteCache
    /// Being fetched.
    var thumbnailsAsked: Set<String> = []
    var thumbnailsFailed: [String: Int] = [:]

    private var feedTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retries = 0

    var pacing: Pacing { engine.env.pacing }

    init(session: SignInSession, engine: ChatEngine) {
        self.session = session
        self.engine = engine
        let client = CereaClient(session: session)
        self.client = client
        sender = APISender(client: client, pacing: engine.env.pacing)
        pager = CursorPager { try await client.conversations(cursor: $0) }
        thumbnails = ByteCache(limit: engine.env.thumbnailBytes)
        draftModel = engine.env.preferences.string(ChatEngine.Key.model)
    }

    func close() {
        closed = true
        stopStreams()
        searchTask?.cancel()
        retryTask?.cancel()
        approvalRetry?.cancel()
        for chat in chats.values { chat.cancel() }
        for attachment in draftAttachments { attachment.task?.cancel() }
    }

    func stopStreams() {
        feedTask?.cancel(); feedTask = nil
        loadTask?.cancel(); loadTask = nil
        for chat in chats.values { chat.stopFollowing() }
    }

    func changed() { engine.changed() }

    /// Runs a request and words its failure. Nil when it failed or the account is gone.
    func attempt<T: Sendable>(_ body: () async throws -> T) async -> Result<T, any Error>? {
        do {
            let value = try await body()
            guard !closed else { return nil }
            engine.succeeded()
            return .success(value)
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) else { return nil }
            return .failure(error)
        }
    }

    // MARK: Reading

    func load() {
        guard !closed, !engine.suspended else { return }
        startFeed()
        thumbnailsFailed = [:]
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.me() }) {
            case .success(let me):
                self.me = me
                if let user = me.user { engine.apply(user) }
                changed()
            case .failure(let error):
                _ = engine.problem(error)
                if closed { return }
                if listPhase == .loading { listPhase = .failed; changed() }
                return
            case nil: return
            }
            retries = 0
            refreshList()
            refreshApprovals()
            if let open = openID.flatMap({ self.chats[$0] }), !open.isNew { refresh(open) }
            await readChoices()
        }
    }

    /// What the composer and the sidebar offer. Each on its own: one that fails leaves the others.
    private func readChoices() async {
        if case .success(let page) = await attempt({ try await self.all { try await self.client.models(cursor: $0) } }) {
            models = page
            changed()
        }
        if case .success(let page) = await attempt({ try await self.all { try await self.client.customModels(cursor: $0) } }) {
            customModels = page
            changed()
        }
        if case .success(let found) = await attempt({ try await self.client.settings() }) {
            settings = found
            changed()
        }
        if case .success(let page) = await attempt({ try await self.all { try await self.client.projects(cursor: $0) } }) {
            projects = page
            changed()
        }
        if case .success(let page) = await attempt({ try await self.all { try await self.client.connectors(cursor: $0) } }) {
            connectors = page
            changed()
        }
    }

    /// A short list, whole.
    private func all<Item>(_ fetch: (String?) async throws -> Page<Item>) async throws -> [Item] {
        var out: [Item] = [], cursor: String?
        for _ in 0..<20 {
            let page = try await fetch(cursor)
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    /// After the server could not be reached, tries again on its own, less and less often.
    func retryLater() {
        guard retryTask == nil, !closed, !engine.suspended else { return }
        retryTask = Task { [weak self] in
            guard let self else { return }
            let wait = pacing.backoff(min(retries + 2, 6))
            retries += 1
            try? await pacing.sleep(wait)
            retryTask = nil
            guard !Task.isCancelled, !closed, !engine.reached else { return }
            engine.retryNow()
        }
    }

    func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    // MARK: The list

    func refreshList() {
        guard !closed else { return }
        if listRefreshing { listAgain = true; return }
        listRefreshing = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                listAgain = false
                switch await attempt({ try await self.pager.refresh() }) {
                case .success(let items):
                    rows = listed(items)
                    hasMore = await pager.hasMore
                    listPhase = .loaded
                case .failure(let error):
                    _ = engine.problem(error)
                    if listPhase == .loading { listPhase = .failed }
                case nil: return
                }
                changed()
            } while listAgain && !closed
            listRefreshing = false
        }
    }

    private func listed(_ items: [ConversationSummary]) -> [ConversationSummary] {
        // Once the server lists a chat made here, its row is the server's: archiving removes it.
        for item in items { chats[item.id]?.newTitle = "" }
        return items.filter { $0.archivedAt == nil }
    }

    func loadMoreChats() {
        guard hasMore, !listRefreshing else { return }
        listRefreshing = true
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.pager.loadMore() }) {
            case .success(let items):
                rows = listed(items)
                hasMore = await pager.hasMore
            case .failure(let error): _ = engine.problem(error)
            case nil: return
            }
            listRefreshing = false
            changed()
            if listAgain { listAgain = false; refreshList() }
        }
    }

    func search(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        searchResults = nil
        searchTask?.cancel()
        changed()
        guard !text.allSatisfy(\.isWhitespace) else { return }
        searchTask = Task { [weak self] in
            guard let self else { return }
            do { try await pacing.sleep(0.25) } catch { return }
            switch await attempt({ try await self.client.conversations(search: text) }) {
            case .success(let page):
                guard searchText == text else { return }
                searchResults = page.items.filter { $0.archivedAt == nil }
                changed()
            case .failure(let error): engine.show(.search, engine.problem(error))
            case nil: return
            }
        }
    }

    // MARK: The feed

    func startFeed() {
        guard feedTask == nil else { return }
        let follower = FeedFollower(client: client, pacing: pacing)
        feedTask = Task { [weak self] in
            for await update in follower.updates() {
                guard let self, !closed else { return }
                take(update)
            }
            if let self, !Task.isCancelled { feedTask = nil }
        }
    }

    private func take(_ update: FeedUpdate) {
        feed = update.state
        switch update.event {
        case .snapshot:
            engine.feedLost = false
            engine.succeeded()
            refreshList()
            refreshApprovals()
            refreshShown()
        case .reply(let reply):
            replyChanged(reply)
        case .approval(let approval, let open):
            if !open { approvals.removeAll { $0.id == approval.id } }
            refreshApprovals(notify: open ? approval.id : nil)
            if approval.conversationId == openID, let chat = chats[approval.conversationId] { refresh(chat) }
        case .conversation(let id, let change):
            if change.known == .deleted {
                rows.removeAll { $0.id == id }
                searchResults?.removeAll { $0.id == id }
                chats.removeValue(forKey: id)?.cancel()
                if openID == id {
                    openID = nil
                    engine.show(.chatDeleted, .gone)
                }
            } else {
                if change.known == .archived {
                    rows.removeAll { $0.id == id }
                    searchResults?.removeAll { $0.id == id }
                    chats[id]?.newTitle = ""
                }
                if id == openID, let chat = chats[id] { refresh(chat) }
            }
            refreshList()
        case .disconnected:
            engine.feedLost = true
        case .failed(let failure):
            if let error = failure.signIn { _ = engine.problem(error) }
            engine.feedLost = true
            feedTask = nil
        case .task, .scheduleRun:
            break
        }
        changed()
    }

    private func replyChanged(_ reply: FeedReply) {
        let unfinished = reply.state.known?.isUnfinished ?? false
        if reply.conversationId == openID, let chat = chats[reply.conversationId] {
            // One being followed tells its own news.
            if chat.followers[reply.messageId] == nil {
                if unfinished { chat.wanted = reply.messageId }
                refresh(chat)
            }
        } else if let chat = chats[reply.conversationId] {
            chat.stale = true
        }
        if !unfinished {
            refreshList()
            if reply.state.known == .done || reply.state.known == .failed {
                tell(reply.state.known == .done ? .reply : .failed, chat: reply.conversationId, title: nil)
            }
        }
    }

    /// A notification, unless the user is looking at that chat.
    private func tell(_ kind: LiveNotification.Kind, chat: String, title: String?) {
        guard !(engine.appActive && openID == chat) else { return }
        let name = title ?? rows.first { $0.id == chat }?.title ?? chats[chat]?.conversation?.title ?? ""
        engine.env.notify(LiveNotification(chatID: chat, title: name, kind: kind, account: key))
    }

    // MARK: Approvals

    func refreshApprovals(notify: String? = nil) {
        guard !closed else { return }
        if let notify { wanting.insert(notify) }
        if approvalsRefreshing { approvalsAgain = true; return }
        approvalsRefreshing = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                approvalsAgain = false
                switch await attempt({ try await self.client.approvals(limit: 100) }) {
                case .success(let page):
                    approvalFailures = 0
                    approvals = page.items.filter { self.answered[$0.id] == nil && !self.closedAsks.contains($0.id) }
                    answering.formIntersection(page.items.map(\.id))
                    for ask in approvals where wanting.remove(ask.id) != nil {
                        tell(.approval, chat: ask.conversationId, title: ask.conversationTitle)
                    }
                    changed()
                case .failure(let error):
                    _ = engine.problem(error)
                    retryApprovals()
                case nil: break
                }
            } while approvalsAgain && !closed
            approvalsRefreshing = false
        }
    }

    private func retryApprovals() {
        guard approvalRetry == nil, !closed, !engine.suspended, approvalFailures < 8 else { return }
        approvalFailures += 1
        let wait = pacing.backoff(min(approvalFailures, 6))
        approvalRetry = Task { [weak self] in
            guard let self else { return }
            try? await pacing.sleep(wait)
            approvalRetry = nil
            if !Task.isCancelled { refreshApprovals() }
        }
    }

    /// Asks the feed announced and the user has not been told of.
    private var wanting: Set<String> = []

    func refreshShown() {
        if let chat = openID.flatMap({ chats[$0] }), !chat.isNew { refresh(chat) }
    }
}
#endif
