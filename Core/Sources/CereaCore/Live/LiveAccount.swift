#if os(macOS) || os(Linux)
import Foundation

/// Everything read with one sign-in: thrown away whole when it ends, so nothing of one account can
/// show to another. A task that comes back late finds `closed` and does nothing.
@MainActor
final class Account {
    let session: SignInSession
    let client: CereaClient
    let engine: ChatEngine
    /// What the pages outside a chat work with.
    let pages: PageContext
    var sender: any MessageSender
    var key = ""
    private(set) var closed = false

    var me: Me?
    var modelsRead = false
    var models: [ChatModel] = []
    var customModels: [CustomModel] = []
    /// None in the list then means there are none.
    var customModelsRead = false
    /// A new read of the model lists that has not started yet, and when the last one did.
    private var modelLook: Task<(models: Bool, custom: Bool), Never>?
    private var modelLookedAt: TimeInterval?
    var settings: Settings?
    var projects: [Project] = []
    var connectors: [Connector] = []

    let pager: CursorPager<ConversationSummary>
    var rows: [ConversationSummary] = []
    var listPhase = LiveListPhase.loading
    var hasMore = false
    var moreFailed = false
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
    /// Asks a whole list no longer had while the feed was lost, whose own list still has them.
    private var prunedAsks: Set<String> = []
    private var approvalRetry: Task<Void, Never>?
    private var approvalFailures = 0
    /// Counters for the order of sends and opened chats.
    var sends = 0
    var uses = 0
    /// Downloads under way, by file version.
    var downloading: [String: Task<Bool, Never>] = [:]
    var feed = FeedState()
    var notices = ScheduleNotices()

    var chats: [String: Chat] = [:]
    var openID: String?
    /// The new chat's choices, kept until it is made.
    var draftModel: String?
    /// A link's model for the chat not yet started; never saved.
    var linkModel: String?
    var draftEffort: String?
    /// Chosen for the chat not yet started.
    var draftApproval: ToolApproval?
    var draftWebSearch: Bool?
    var draftKnowledge: [LiveChoices.Base] = []
    /// How often the user chose knowledge for a new chat.
    var knowledgeChoices = 0
    /// The chat ("" for a new one) whose text holds spoken words.
    var dictatedIn: String?
    /// Raised when a save of the settings is answered: a read under way by then is older.
    var settingsSaves = 0
    /// The id each new chat had here before the server gave it one, to that one.
    var madeAs: [String: String] = [:]
    var draftAttachments: [PendingFile] = []
    /// The words last given to be saved.
    private var kept: [UnsentText] = []
    /// What an earlier run saved with a message's id and the server has not said about yet. Nil: not read.
    var left: [UnsentText]?
    var settling: Task<Void, Never>?
    var settlePause = Pause()
    /// Chats the user is deleting here: what waited in them goes with them.
    var deletingHere: Set<String> = []
    /// Chats the server said are gone.
    var gone: Set<String> = []

    let thumbnails: ByteCache
    /// Being fetched.
    var thumbnailsAsked: Set<String> = []
    var thumbnailsFailed: [String: Int] = [:]

    /// Whether the server counts an artifact's versions on a branch; nil until it was asked.
    var countsByBranch: Bool?
    var askingCountsByBranch = false
    var countsByBranchFailures = 0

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
        pages = PageContext(client: client, engine: engine)
        let plain = APISender(client: client, pacing: engine.env.pacing)
        sender = plain
        pager = CursorPager { try await client.conversations(cursor: $0) }
        thumbnails = ByteCache(limit: engine.env.thumbnailBytes)
        draftModel = engine.env.preferences.string(ChatEngine.Key.model)
        if let locate = engine.env.deviceLocation {
            var located = plain
            located.location = { [weak self] in
                guard await self?.sendsDeviceLocation == true else { return nil }
                let place = await locate()
                // Turned off while it was being read.
                return await self?.sendsDeviceLocation == true ? place : nil
            }
            sender = located
        }
    }

    /// By the choice the user sees: one still on its way to the server counts.
    var sendsDeviceLocation: Bool {
        let on = (pages.shownLocationMode ?? settings?.locationMode) == "device"
        if !on { engine.env.forgetLocation() }
        return on
    }

    func close() {
        closed = true
        pages.close()
        stopStreams()
        searchTask?.cancel()
        retryTask?.cancel()
        approvalRetry?.cancel()
        settling?.cancel()
        for chat in chats.values { chat.cancel() }
        for attachment in draftAttachments { attachment.task?.cancel() }
    }

    func stopStreams() {
        feedTask?.cancel(); feedTask = nil
        loadTask?.cancel(); loadTask = nil
        for chat in chats.values { chat.stopFollowing() }
        feed.connected = false
    }

    func changed() {
        if !closed {
            let now = chats.sorted { $0.key < $1.key }.flatMap { waitingTexts($0.value) } + leftover()
            if now != kept { kept = now; engine.env.keepUnsent(now) }
        }
        engine.changed()
    }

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
                engine.accountInfo.caveat = me.caveat.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
                if pages.features != me.features { pages.features = me.features }
                pages.limits = me.limits
                pages.version = me.version
                pages.webPages = me.webPages
                pages.revision = (try? await client.session.discovery().revision) ?? pages.revision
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
            retryWaiting()
            refreshList()
            refreshApprovals()
            if let open = openID.flatMap({ self.chats[$0] }), !open.isNew { refresh(open) }
            await readChoices()
        }
    }

    /// What the composer and the sidebar offer. Each on its own: one that fails leaves the others.
    func readChoices() async {
        if case .success(let page) = await attempt({ try await self.all { try await self.client.models(cursor: $0) } }) {
            models = page
            modelsRead = true
            checkLinkModel()
            changed()
        }
        if case .success(let page) = await attempt({ try await self.all { try await self.client.customModels(cursor: $0) } }) {
            customModels = page
            customModelsRead = true
            checkLinkModel()
            changed()
        }
        // Read again where a save was answered meanwhile: the older answer would undo it.
        for _ in 0..<3 {
            let saves = settingsSaves
            guard case .success(let found) = await attempt({ try await self.client.settings() }) else { break }
            guard saves == settingsSaves else { continue }
            settings = found
            changed()
            break
        }
        await readProjects()
        if case .success(let page) = await attempt({ try await self.all { try await self.client.connectors(cursor: $0) } }) {
            connectors = page
            changed()
        }
    }

    /// The open chat's model is not in the lists, which may be old (read at start) or short (a server
    /// whose gateway is slow): they are read again before the chat says that it is gone.
    func lookForModel(_ id: String, in chat: Chat) {
        let look = modelLook ?? Task { await self.readModelsAgain() }
        modelLook = look
        let use = chat.used
        Task { [weak self] in
            let read = await look.value
            guard let self, !closed, chat.used == use else { return }
            if id.hasPrefix("custom:") ? read.custom : read.models {
                chat.modelSought = id
            } else {
                // Asked again while the chat stays open; the next read waits out the half minute.
                guard chat.modelFailures < 3 else { return }
                chat.modelFailures += 1
                chat.modelAsked = nil
            }
            changed()
        }
    }

    /// Not more often than every half minute, however many chats are opened.
    private func readModelsAgain() async -> (models: Bool, custom: Bool) {
        if let last = modelLookedAt {
            let wait = last + 30 - pacing.uptime()
            if wait > 0 { try? await pacing.sleep(wait) }
        }
        // What asks from here on gets a later read.
        modelLook = nil
        modelLookedAt = pacing.uptime()
        var read = (models: false, custom: false)
        guard !closed else { return read }
        switch await attempt({ try await self.all { try await self.client.models(cursor: $0) } }) {
        case .success(let page): (models, modelsRead, read.models) = (page, true, true)
        case .failure(let error): _ = engine.problem(error)
        case nil: return read
        }
        switch await attempt({ try await self.all { try await self.client.customModels(cursor: $0) } }) {
        case .success(let page): (customModels, customModelsRead, read.custom) = (page, true, true)
        case .failure(let error): _ = engine.problem(error)
        case nil: return read
        }
        checkLinkModel()
        changed()
        return read
    }

    /// The models and the user's own choice, where they are not known yet. What went wrong, when there
    /// is no model to use.
    func readModels() async -> LiveProblem? {
        var problem: LiveProblem?
        if models.isEmpty {
            switch await attempt({ try await self.all { try await self.client.models(cursor: $0) } }) {
            case .success(let page): (models, modelsRead) = (page, true)
            case .failure(let error): problem = engine.problem(error)
            case nil: return .other
            }
        }
        if !customModelsRead, (linkModel ?? draftModel)?.hasPrefix("custom:") == true {
            // Where this fails, the chosen id is used as it is.
            switch await attempt({ try await self.all { try await self.client.customModels(cursor: $0) } }) {
            case .success(let page): (customModels, customModelsRead) = (page, true)
            case .failure(let error): _ = engine.problem(error)
            case nil: return .other
            }
        }
        // A save answered meanwhile has brought newer ones.
        if settings == nil, case .success(let found) = await attempt({ try await self.client.settings() }),
           settings == nil { settings = found }
        checkLinkModel()
        changed()
        return models.isEmpty && defaultModel == nil ? problem : nil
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
                    let now = listed(items)
                    // What another page of the window lists is read again when this list moved.
                    if listPhase == .loaded, now != rows { pages.chatsRevision += 1 }
                    rows = now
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
        if moreFailed { moreFailed = false; changed() }
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.pager.loadMore() }) {
            case .success(let items):
                rows = listed(items)
                hasMore = await pager.hasMore
            case .failure(let error):
                _ = engine.problem(error)
                moreFailed = true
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

    func restartFeed() {
        feedTask?.cancel(); feedTask = nil
        startFeed()
    }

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
        // The lost feed hands on its old list; a connected one says anew what is open.
        if feed.connected { prunedAsks = [] } else { feed.approvals.removeAll { prunedAsks.contains($0.id) } }
        switch update.event {
        case .snapshot, .agent, .agentAsk, .agentsLapsed, .computer, .reply, .conversation:
            engine.agents?.take(update.event)
            if update.event == .snapshot, let found = update.state.agents { engine.agents?.take(found) }
        default: break
        }
        switch update.event {
        case .snapshot:
            engine.feedLost = false
            engine.succeeded()
            // One answered elsewhere while the feed was lost: the list read next can fail or lag.
            let listed = Set(feed.approvals.map(\.id))
            approvals.removeAll { !listed.contains($0.id) }
            refreshList()
            refreshApprovals()
            refreshShown()
            engine.computer?.computerFeed()
        case .computer, .connector:
            engine.computer?.computerFeed()
        case .reply(let reply):
            replyChanged(reply)
        case .waitingMessages(let id):
            if id == openID, let chat = chats[id] { refresh(chat) }
            else { chats[id]?.stale = true }
        case .approval(let approval, let open):
            if !open { approvals.removeAll { $0.id == approval.id } }
            refreshApprovals(notify: open ? approval.id : nil)
            if approval.conversationId == openID, let chat = chats[approval.conversationId] { refresh(chat) }
        case .conversation(let id, let change):
            pages.chatsRevision += 1
            if change.known == .deleted {
                if let chat = chats[id] { abandonWaiting(chat) }
                else if !deletingHere.contains(id) { engine.env.chatLost(id) }
                gone.insert(id)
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
            if let chat = openChat { pollWaiting(chat) }
        case .failed(let failure):
            if let error = failure.signIn { _ = engine.problem(error) }
            engine.feedLost = true
            feedTask = nil
            if let chat = openChat { pollWaiting(chat) }
        case .scheduleRun(let run):
            pages.schedulesRevision += 1
            ran(run)
        case .task(let task):
            taskChanged(task)
        case .agent, .agentAsk, .agentsLapsed:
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
            let schedule = scheduleBehind(reply)
            if let state = reply.state.known { tellReply(state, chat: reply.conversationId, schedule: schedule) }
        }
    }

    /// A notification, unless the user is looking at that chat.
    func tell(_ kind: LiveNotification.Kind, chat: String, title: String?, schedule: String? = nil,
              agent: AgentRef? = nil, task: String? = nil) {
        guard !(engine.appActive && openID == chat) else { return }
        let name = title ?? rows.first { $0.id == chat }?.title ?? chats[chat]?.conversation?.title ?? schedule ?? ""
        engine.env.notify(LiveNotification(chatID: chat, title: name, kind: kind, account: key, agent: agent,
                                           schedule: schedule, task: task))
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
                    // A lost feed still lists what was answered since: a whole list says what is left.
                    if !feed.connected, page.nextCursor == nil {
                        let open = Set(page.items.map(\.id))
                        prunedAsks.formUnion(feed.approvals.map(\.id).filter { !open.contains($0) })
                        feed.approvals.removeAll { !open.contains($0.id) }
                    }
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

    /// The "Needs You" list found something else than before, or answered: the counts are read again.
    /// The feed may be down while everything else works.
    func recheckWaiting(computers: [String]) {
        refreshApprovals()
        guard let space = engine.agents?.space else { return }
        for computer in computers {
            space.refreshAsks(computer, held: true)
            // A session's own state says that it waits too.
            space.refreshTree(computer)
        }
    }

    /// Whether what the counts come from still differs from what the "Needs You" list found: the
    /// open asks of the chats, `all` of them or not, and of each computer that was read whole.
    func waitingDiffers(chats found: [String], all: Bool, computers: [String: [AgentAsk]]) -> Bool {
        let over = closedAsks.union(answered.keys)
        let held = Set(approvals.map(\.id) + feed.approvals.map(\.id)).subtracting(over)
        let listed = found.filter { !over.contains($0) }
        // One page of them is held here.
        if !Set(listed.prefix(100)).isSubset(of: held) || (all && !held.isSubset(of: listed)) { return true }
        guard let space = engine.agents?.space else { return false }
        return computers.contains { space.differs($0.key, from: $0.value) }
    }

    func refreshShown() {
        if let chat = openID.flatMap({ chats[$0] }), !chat.isNew { refresh(chat) }
    }
}
#endif
