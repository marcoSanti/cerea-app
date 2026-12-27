#if os(macOS) || os(Linux)
import Foundation

/// Runs one read at a time; what is asked meanwhile makes one more after it, not sooner than
/// `interval` after the last began. So a burst of events costs two reads.
@MainActor
final class Coalesced {
    private var task: Task<Void, Never>?
    private var again = false
    private var last: TimeInterval?

    /// Gives up the read under way, whose connection may be dead: the next one starts at once.
    func cancel() {
        task?.cancel()
        task = nil
        again = false
        last = nil
    }

    func run(_ pacing: Pacing, every interval: TimeInterval, _ body: @escaping @MainActor () async -> Bool) {
        if task != nil { again = true; return }
        task = Task { @MainActor in
            var more = true
            while more, !Task.isCancelled {
                again = false
                if let last {
                    let left = min(interval, last + interval - pacing.uptime())
                    if left > 0 { try? await pacing.sleep(left) }
                }
                if Task.isCancelled { return }
                last = pacing.uptime()
                more = await body() && again
            }
            if !Task.isCancelled { task = nil }
        }
    }
}

/// One computer's folders and sessions.
@MainActor
final class ComputerTree {
    var folders: [WorkspaceRecord] = []
    /// Sub-agents included.
    var agents: [String: AgentRecord] = [:]
    var loaded = false
    var failed = false
    let reads = Coalesced()
    /// What the feed said while a read was under way, to put over what it brings.
    var touched: [String: Open<AgentState>]?

    func folder(_ id: String) -> WorkspaceRecord? { folders.first { $0.id == id } }
}

/// Everything read with one sign-in.
@MainActor
final class AgentsSpace {
    var client: CereaClient
    /// The next read of the computers reads all their sessions too.
    var sessionsWanted = false
    /// Waits to read the computers again while an upgrade runs.
    var upgradeWait: Task<Void, Never>?
    var key: String
    unowned let engine: AgentsEngine
    /// Kept here: a task can outlive the engine by a moment.
    private let env: AgentsEnvironment
    private(set) var closed = false

    var reauthentication: Reauthentication?
    /// Counts recent sign-ins: a refusal of an earlier request asks for none.
    var signIns = 0
    /// How often a recent sign-in was asked for.
    private var lapses = 0

    var phase = AgentsState.Phase.loading
    var machines: [AgentMachine] = []
    /// Of the same list, those that run no coding agents.
    var others: [AgentMachine] = []
    var trees: [String: ComputerTree] = [:]
    let machineReads = Coalesced()

    /// Which chat started, or last prompted, a session.
    var links: [AgentRef: String] = [:]
    /// Kept as their own: no chat's, also not that of a session above.
    var detached: Set<AgentRef> = []
    var archivedChats: Set<String> = []
    /// The server says which sessions chats own, and lets one be taken out.
    var ownership = false
    /// Being deleted with their chat.
    var hidden: Set<AgentRef> = []
    /// Sessions a finished read of the links covered; the others have no row yet.
    var linksAsked: Set<AgentRef> = []
    var linksFailed = false
    let linkReads = Coalesced()
    var linkRetries = 0
    var linkRetry: Task<Void, Never>?
    /// Chats with a reply being written.
    var generating: Set<String> = []

    /// What waits to be answered, by computer.
    var asks: [String: [AgentAsk]] = [:]
    var askReads: [String: Coalesced] = [:]
    /// Asks to tell of once they are read.
    var announcing: Set<String> = []
    /// Asks told of, or there when the app connected.
    var announced: Set<String> = []
    /// The feed's states of the top sessions.
    var feedStates: [AgentRef: AgentState] = [:]
    var heardSnapshot = false

    /// The sessions of the cards in the chat on screen.
    var watched: Set<AgentRef> = []
    /// Of those, the ones a whole list of their computer's sessions has been read for since.
    var looked: Set<AgentRef> = []
    var cardAnswering: Set<String> = []
    /// Words of a turn that is being taken back to be tried again.
    var retrying: [UUID: UnsentText] = [:]
    var cardAnswered: [AgentRef: [(Approval, LiveAnswer)]] = [:]

    var views: [AgentRef: SessionView] = [:]
    var openRef: AgentRef?
    var besideRef: AgentRef?
    var viewUses = 0

    var changes: AgentChanges?
    var changesRef: AgentRef?
    var changesNumber = 0
    /// Raised when the new-session sheet is opened or closed.
    var sheetNumber = 0

    var draft: AgentStart?
    var startNumber = 0
    /// The user's "Begin in" and model for new sessions, once read for the sheet.
    var startDefaults: (step: AgentPermissions?, model: String?)?
    /// The sheet's permissions were chosen by hand: the default no longer applies.
    var startChosePermissions = false
    /// A session asked for that may be there: looked for before anything is made again.
    var unsureStart: UnsureStart?

    var notice: AgentsNotice?
    var noticeCount = 0

    var pacing: Pacing { env.pacing }
    var lapsed: Bool { reauthentication != nil }

    init(account: AgentsAccount, engine: AgentsEngine) {
        client = account.client
        key = account.key
        self.engine = engine
        env = engine.env
    }

    func start() {
        refreshMachines()
        refreshLinks()
        watched = engine.watched
    }

    func close() {
        closed = true
        linkRetry?.cancel()
        stopStreams()
        for view in views.values { view.close() }
        views = [:]
    }

    func changed() {
        guard !closed else { return }
        engine.changed()
    }

    func unsentTexts() -> [UnsentText] {
        views.values.flatMap { view in view.pending.filter { !view.has($0.id) }.map { (view.ref, $0) } }
            .sorted { $0.1.date < $1.1.date }
            .map { UnsentText(chatID: $0.0.draftKey, text: $0.1.text) }
            + retrying.values
    }

    // MARK: Problems

    /// Runs a request. Nil when the account is gone; a refusal for want of a recent sign-in is
    /// acted on here.
    func attempt<T: Sendable>(_ body: () async throws -> T) async -> Result<T, any Error>? {
        let signIn = signIns
        do {
            let value = try await body()
            guard !closed else { return nil }
            return .success(value)
        } catch {
            // A read given up fails in ways of its own.
            guard !closed, !(error is CancellationError), !Task.isCancelled else { return nil }
            act(on: error, signIn: signIn)
            return .failure(error)
        }
    }

    func act(on error: any Error, signIn: Int) {
        switch error as? SignInError {
        case .reauthRequired(let renewal)?:
            if signIn == signIns { lapse(renewal) }
        case .signInRequired?, .notSignedIn?:
            engine.signInEnded?()
        default: break
        }
    }

    static func problem(_ error: any Error) -> AgentsProblem {
        if let error = error as? SignInError {
            if case .unavailable = error { return .offline }
            return .other
        }
        guard let error = error as? APIError else { return .other }
        switch error.code.known {
        case .computer_offline: return .computerOffline
        case .computer_did_not_answer: return .unsure
        case .not_supported_by_computer: return .notSupported
        case .approval_changed: return .askChanged
        case .already_answered: return .alreadyAnswered
        default:
            if error.status == 504 { return .unsure }
            return error.detail.isEmpty ? .other : .server(error.detail)
        }
    }

    /// Whether what was asked may have been done although it failed.
    static func unsure(_ error: any Error) -> Bool {
        if let error = error as? SignInError {
            if case .unavailable = error { return true }
            return false
        }
        guard let error = error as? APIError else { return true }
        switch error.code.known {
        case .computer_did_not_answer, .upstream_error, .upstream_timeout, .internal: return true
        case .computer_offline, .unavailable: return false
        default: return error.status >= 500
        }
    }

    func show(_ what: AgentsNotice.What, _ problem: AgentsProblem) {
        noticeCount += 1
        notice = AgentsNotice(id: noticeCount, what: what, problem: problem)
        changed()
    }

    func show(_ what: AgentsNotice.What, error: any Error) {
        // Said by the phase.
        if case .reauthRequired? = error as? SignInError { return }
        show(what, Self.problem(error))
    }

    func dismissNotice() { notice = nil; changed() }

    // MARK: The recent sign-in

    /// Nil when only a stream said so: asking again says how to sign in.
    func lapse(_ renewal: Reauthentication?) {
        guard let renewal else { return refreshMachines() }
        lapses += 1
        reauthentication = renewal
        stopStreams()
        changed()
    }

    func signedInAgain() {
        signIns += 1
        reauthentication = nil
        reload()
        changed()
    }

    func stopStreams() {
        for view in views.values { view.stopFollowing() }
    }

    func cancelReads() {
        machineReads.cancel()
        upgradeWait?.cancel()
        upgradeWait = nil
        linkReads.cancel()
        for reads in askReads.values { reads.cancel() }
        for tree in trees.values { tree.reads.cancel() }
        for view in views.values {
            view.details.cancel()
            view.subagentReads.cancel()
        }
    }

    func reload() {
        guard !closed else { return }
        if phase == .failed { phase = .loading }
        refreshMachines()
        refreshLinks()
        for ref in [openRef, besideRef].compactMap({ $0 }) {
            if let view = views[ref] { load(view) }
        }
        for computer in askReads.keys { refreshAsks(computer) }
        if changes != nil { readChanges() }
        // A sheet that could not be filled, or is being filled over what may be a dead connection,
        // is filled now.
        if let draft, !draft.starting, draft.loading || (draft.models.isEmpty && draft.modes.isEmpty) {
            self.draft?.problem = nil
            loadStart()
        }
        changed()
    }

    // MARK: Computers and their sessions

    static func status(_ machine: AgentMachine) -> AgentComputer.Status {
        if machine.pending == true { return .unconfirmed }
        if machine.enrollAgain != nil || machine.agents?.detail?.credential == "expired" { return .expired }
        return machine.online ? .online : .offline
    }

    private static func runsAgents(_ machine: AgentMachine) -> Bool {
        machine.agents?.used == true && machine.kind != "browser"
    }

    /// What the screens show of a computer, whatever it is used for.
    private static func listed(_ machine: AgentMachine) -> AgentComputer {
        var computer = AgentComputer(
            id: machine.id, name: machine.name, status: status(machine),
            cloud: machine.kind == "cloud_environment" || machine.agents?.detail?.cloudEnvironmentId != nil)
        computer.browser = machine.kind == "browser"
        computer.lastSeen = parseDate(machine.lastSeenAt)
        computer.machineID = machine.machineId
        return computer
    }

    func isOnline(_ computer: String) -> Bool {
        machines.first { $0.id == computer }.map { Self.status($0) == .online } ?? false
    }

    private func allMachines() async throws -> [AgentMachine] {
        var out: [AgentMachine] = [], cursor: String?
        for _ in 0..<20 {
            let page = try await client.agentMachines(cursor: cursor)
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    /// The computers, and then the sessions of each that is online, all at once: none waits for
    /// another. Without `sessions`, only of those not read yet.
    func refreshMachines(sessions: Bool = true) {
        guard !closed else { return }
        if sessions { sessionsWanted = true }
        machineReads.run(pacing, every: 2) { [weak self] in
            guard let self, !closed, !engine.suspended else { return false }
            let lapse = lapses
            let all = sessionsWanted
            sessionsWanted = false
            switch await attempt({ try await self.allMachines() }) {
            case .success(let found):
                machines = found.filter(Self.runsAgents)
                others = found.filter { !Self.runsAgents($0) }
                phase = machines.isEmpty ? .hidden : .ready
                for id in trees.keys where !machines.contains(where: { $0.id == id }) {
                    trees[id] = nil
                    asks[id] = nil
                }
                for machine in machines where Self.status(machine) == .online && (all || trees[machine.id] == nil) {
                    refreshTree(machine.id)
                }
                for ref in [openRef, besideRef].compactMap({ $0 }) {
                    guard let view = views[ref] else { continue }
                    // A stream that was refused gets another try; a session that is gone does not.
                    if view.dead, !view.gone {
                        view.dead = false
                        view.stopFollowing()
                    }
                    if view.follower == nil { follow(view) }
                }
                // Read since it was asked for: the sign-in there is now will do.
                if lapsed, lapse == lapses { signedInAgain() }
                followUpgrades()
            case .failure(let error):
                if all { sessionsWanted = true }
                switch (error as? APIError)?.code.known {
                case .forbidden?, .not_found?:
                    machines = []; others = []; trees = [:]; asks = [:]
                    phase = .hidden
                default:
                    if phase == .loading, !lapsed { phase = .failed }
                    // One known to run is followed on: its end has no other news.
                    followUpgrades()
                }
            case nil: return false
            }
            changed()
            return true
        }
    }

    /// An upgrade's end comes with no event of its own: the computers are read while one runs.
    private func followUpgrades() {
        guard upgradeWait == nil, machines.contains(where: { $0.galopin?.info.run?.state == .running }) else { return }
        let pacing = pacing
        upgradeWait = Task { @MainActor [weak self] in
            try? await pacing.sleep(5)
            if Task.isCancelled { return }
            self?.upgradeWait = nil
            self?.refreshMachines()
        }
    }

    func refreshTree(_ computer: String) {
        guard !closed, !lapsed, isOnline(computer) else { return }
        let tree = trees[computer] ?? ComputerTree()
        trees[computer] = tree
        tree.reads.run(pacing, every: 2) { [weak self] in
            guard let self, !closed, !engine.suspended, !lapsed, trees[computer] === tree, isOnline(computer) else {
                return false
            }
            await read(tree, computer)
            return !closed
        }
    }

    private func read(_ tree: ComputerTree, _ computer: String) async {
        let client = client
        tree.touched = [:]
        // A list asked for before a card was shown says nothing about its session being gone.
        let asked = watched.filter { $0.computer == computer }
        let marks = views.compactMapValues { $0.ref.computer == computer ? $0.permissions.mark : nil }
        // One given up leaves it to the read that took its place.
        defer { if !Task.isCancelled { tree.touched = nil } }
        let found = await attempt {
            async let folders = Self.folders(client, computer)
            async let agents = Self.agents(client, computer)
            return (try await folders, try await agents)
        }
        guard trees[computer] === tree else { return }
        switch found {
        case .success(let (folders, (agents, complete))):
            tree.folders = folders
            var next = complete ? [:] : tree.agents
            for agent in agents { next[agent.id] = agent }
            for (id, state) in tree.touched ?? [:] { Self.set(state, of: &next[id]) }
            tree.agents = next
            for (ref, mark) in marks {
                if let view = views[ref], let record = next[ref.agent] { permissionsSeen(view, record, since: mark) }
            }
            tree.loaded = true
            if complete { looked.formUnion(asked) }
            tree.failed = false
            let unknown = agents.contains { !linksAsked.contains(AgentRef(computer: computer, agent: $0.id)) }
            if unknown { refreshLinks() }
        case .failure:
            tree.failed = true
        case nil: return
        }
        changed()
    }

    private static func folders(_ client: CereaClient, _ computer: String) async throws -> [WorkspaceRecord] {
        var out: [WorkspaceRecord] = [], cursor: String?
        for _ in 0..<20 {
            let page = try await client.workspaces(computer: computer, cursor: cursor)
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    /// False when a session that is missing may still be there.
    private static func agents(_ client: CereaClient, _ computer: String) async throws -> ([AgentRecord], Bool) {
        var out: [AgentRecord] = [], cursor: String?, complete = true
        for _ in 0..<40 {
            let page = try await client.agents(computer: computer, cursor: cursor)
            out += page.items
            complete = complete && page.complete != false
            cursor = page.nextCursor
            if cursor == nil { return (out, complete) }
        }
        return (out, false)
    }

    /// The feed's word on a top session, in the tree's terms.
    private static func set(_ state: Open<AgentState>, of record: inout AgentRecord?) {
        guard record != nil, record?.parentId == nil else { return }
        switch state.known {
        case .running, .waiting_approval, .error: record?.treeState = state
        case .idle, .gone: record?.treeState = nil
        case nil: break
        }
    }

    func record(_ ref: AgentRef) -> AgentRecord? { trees[ref.computer]?.agents[ref.agent] }

    /// The top session of a session's tree, as far as what is held tells.
    func root(of ref: AgentRef) -> AgentRef {
        var at = ref
        var seen: Set<AgentRef> = []
        while seen.insert(at).inserted {
            guard let parent = record(at)?.parentId ?? views[at]?.parent?.agent else { break }
            at = AgentRef(computer: at.computer, agent: parent)
        }
        return at
    }

    // MARK: Chats

    /// The chat of a session: its own link, else that of the nearest session above it.
    func chat(of ref: AgentRef) -> String? {
        var at = ref
        var seen: Set<AgentRef> = []
        while seen.insert(at).inserted {
            if detached.contains(at) { return nil }
            if let chat = links[at] { return chat }
            let record = record(at)
            let starter = record?.startedBy
            guard let up = record?.parentId ?? (starter?.computerId == nil ? starter?.agentId : nil) else { break }
            at = AgentRef(computer: at.computer, agent: up)
        }
        return nil
    }

    private var knownRefs: Set<AgentRef> {
        Set(trees.flatMap { computer, tree in tree.agents.keys.map { AgentRef(computer: computer, agent: $0) } })
    }

    func refreshLinks() {
        guard !closed else { return }
        linkReads.run(pacing, every: 1) { [weak self] in
            guard let self, !closed, !engine.suspended else { return false }
            await readLinks()
            return !closed
        }
    }

    func readLinks() async {
        let covered = knownRefs
        let client = client
        let newer = ((try? await client.session.discovery().revision) ?? 0) >= CereaClient.ownedSessionsRevision
        let found = await attempt { () -> [AgentChatLink] in
            var out: [AgentChatLink] = [], cursor: String?
            for _ in 0..<40 {
                let page = try await client.agentChatLinks(cursor: cursor, all: newer)
                out += page.items
                cursor = page.nextCursor
                if cursor == nil { break }
            }
            return out
        }
        switch found {
        case .success(let found):
            func ref(_ link: AgentChatLink) -> AgentRef { AgentRef(computer: link.computerId, agent: link.agentId) }
            links = Dictionary(found.filter { $0.detached != true }.map { (ref($0), $0.conversationId) },
                               uniquingKeysWith: { _, new in new })
            detached = Set(found.filter { $0.detached == true }.map(ref))
            archivedChats = Set(found.filter { $0.archived == true }.map(\.conversationId))
            ownership = newer
            linksAsked = covered
            linksFailed = false
            if !knownRefs.subtracting(covered).isEmpty { refreshLinks() }
            holdOn()
        case .failure: linksFailed = true
        case nil: return
        }
        changed()
    }

    /// A link is written once the chat's prompt is sent: while one is being written, a session with
    /// none is asked about again.
    private func holdOn() {
        guard !generating.isEmpty, linkRetry == nil, linkRetries < 6 else { return }
        linkRetries += 1
        let sleep = pacing.sleep
        linkRetry = Task { [weak self] in
            try? await sleep(5)
            guard let self, !closed, !Task.isCancelled else { return }
            linkRetry = nil
            refreshLinks()
        }
    }

    func chatsChanged() {
        if !linksAsked.isEmpty { refreshLinks() }
    }

    func keepAsOwn(_ ref: AgentRef) {
        guard !lapsed else { return }
        let client = client
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await client.detachAgent(ref) }) {
            case .success: break
            case .failure(let error): show(.keepOwn, error: error)
            case nil: return
            }
            refreshLinks()
        }
    }

    // MARK: Sessions deleted with their chat

    func hide(_ refs: [AgentRef]) {
        guard !refs.isEmpty else { return }
        hidden.formUnion(refs)
        changed()
    }

    func settle(_ refs: [AgentRef], deleted: Bool, unlisted: Bool) {
        hidden.subtract(refs)
        if deleted {
            for ref in refs { forget(ref) }
            // The computers no longer list a session that waits to be deleted.
            for computer in unlisted ? Array(trees.keys) : Array(Set(refs.map(\.computer))) { refreshTree(computer) }
            chatsChanged()
        }
        changed()
    }

    /// Also its sub-agents.
    private func isHidden(_ ref: AgentRef) -> Bool {
        var at = ref
        var seen: Set<AgentRef> = []
        while !hidden.isEmpty, seen.insert(at).inserted {
            if hidden.contains(at) { return true }
            guard let parent = record(at)?.parentId else { break }
            at = AgentRef(computer: at.computer, agent: parent)
        }
        return false
    }

    // MARK: The feed

    func take(_ event: FeedEvent) {
        guard !closed else { return }
        switch event {
        case .snapshot:
            refreshMachines()
            refreshLinks()
        case .agent(let agent): take(agent)
        case .agentAsk(let ask, let open): take(ask, open: open)
        case .agentsLapsed: refreshMachines()
        case .computer: refreshMachines()
        case .conversation: if !linksAsked.isEmpty { refreshLinks() }
        case .reply(let reply):
            if reply.state.known?.isUnfinished == true {
                if generating.insert(reply.conversationId).inserted { linkRetries = 0 }
            } else if generating.remove(reply.conversationId) != nil {
                refreshLinks()
            }
        default: break
        }
    }

    private static func key(_ computer: String, _ agent: String, _ id: String) -> String {
        computer + "\n" + agent + "\n" + id
    }

    /// What is there when the app connects is not news.
    func take(_ found: FeedAgents) {
        guard !closed else { return }
        let agents = found.states, waiting = found.asks
        var states: [AgentRef: AgentState] = [:]
        for agent in agents { if let state = agent.state.known { states[agent.ref] = state } }
        feedStates = states
        for (computer, tree) in trees where isOnline(computer) {
            // One that is not listed is idle.
            for id in Array(tree.agents.keys) {
                let state = states[AgentRef(computer: computer, agent: id)]
                Self.set(Open(state ?? .idle), of: &tree.agents[id])
            }
        }
        for ask in waiting {
            let key = Self.key(ask.computerId, ask.agentId, ask.id)
            // After a reconnect, one not heard of is new.
            if heardSnapshot, !announced.contains(key) { announcing.insert(key) }
            announced.insert(key)
        }
        heardSnapshot = true
        // One answered elsewhere while the feed was lost is not listed, and had no event.
        var computers = Set(waiting.map(\.computerId))
        if found.asksListed {
            let listed = Set(waiting.map { Self.key($0.computerId, $0.agentId, $0.id) })
            for (computer, held) in asks where !held.isEmpty {
                computers.insert(computer)
                asks[computer] = held.filter { listed.contains(Self.key(computer, $0.agentId, $0.id)) }
            }
        }
        // Also one that has nothing held now: the computer says what is still open.
        for computer in computers { refreshAsks(computer, held: true) }
        for ref in [openRef, besideRef].compactMap({ $0 }) { refreshAsks(ref.computer) }
        changed()
    }

    private func take(_ agent: FeedAgent) {
        guard let state = agent.state.known else { return }
        let ref = agent.ref
        let held = record(ref)
        let previous = feedStates[ref] ?? held?.treeState?.known
        feedStates[ref] = state == .gone || state == .idle ? nil : state
        if let tree = trees[ref.computer] {
            Self.set(agent.state, of: &tree.agents[ref.agent])
            tree.touched?[ref.agent] = agent.state
        }
        // Only a turn that was seen at work has ended: one that comes back after a lost
        // connection is not new.
        if previous == .running || previous == .waiting_approval, state == .idle || state == .error {
            ended(ref, failed: state == .error)
        }
        // Also said when it was made, renamed or deleted: the lists say which.
        refreshTree(ref.computer)
        changed()
    }

    private func take(_ ask: FeedAgentAsk, open: Bool) {
        let key = Self.key(ask.computerId, ask.agentId, ask.id)
        if open {
            if announced.insert(key).inserted { announcing.insert(key) }
        } else {
            announcing.remove(key)
            asks[ask.computerId]?.removeAll { $0.agentId == ask.agentId && $0.id == ask.id }
        }
        refreshAsks(ask.computerId)
        changed()
    }

    // MARK: Asks

    /// An ask read from the computer, when one of its sessions is followed, or one is to be told of.
    /// `held`: it has or had asks here, so it is read whatever else is shown.
    func refreshAsks(_ computer: String, held: Bool = false) {
        guard !closed, !lapsed else { return }
        let wanted = held || [openRef, besideRef].contains { $0?.computer == computer }
            || announcing.contains { $0.hasPrefix(computer + "\n") }
            || !(asks[computer] ?? []).isEmpty
            || watched.contains { $0.computer == computer }
        guard wanted else { return }
        let reads = askReads[computer] ?? Coalesced()
        askReads[computer] = reads
        reads.run(pacing, every: 1) { [weak self] in
            guard let self, !closed, !engine.suspended, !lapsed else { return false }
            let client = client
            let found = await attempt { () -> ([AgentAsk], Bool) in
                var out: [AgentAsk] = [], cursor: String?, complete = true
                for _ in 0..<20 {
                    let page = try await client.agentAsks(computer: computer, cursor: cursor)
                    out += page.items
                    complete = complete && page.complete != false
                    cursor = page.nextCursor
                    if cursor == nil { break }
                }
                return (out, complete)
            }
            guard case .success(let (found, complete))? = found else { return !closed }
            var next = found
            // Not known to be gone.
            if !complete {
                next += (asks[computer] ?? []).filter { old in
                    !found.contains { $0.id == old.id && $0.agentId == old.agentId }
                }
            }
            asks[computer] = next
            for ask in next {
                if announcing.remove(Self.key(computer, ask.agentId, ask.id)) != nil { announce(ask) }
            }
            changed()
            return true
        }
    }

    /// Whether the asks and states held of an online computer say other than `found`, all that waits there.
    func differs(_ computer: String, from found: [AgentAsk]) -> Bool {
        guard !lapsed, isOnline(computer) else { return false }
        func keys(_ list: [AgentAsk]) -> Set<String> { Set(list.map { Self.key(computer, $0.agentId, $0.id) }) }
        if keys(asks[computer] ?? []) != keys(found) { return true }
        // A session's own state says that it waits too.
        let waiting = Set(found.map(\.rootAgentId))
        return trees[computer]?.agents.values.contains {
            $0.parentId == nil && $0.treeState?.known == .waiting_approval && !waiting.contains($0.id)
        } == true
    }

    // MARK: Notifications

    /// On screen, in the window or beside a chat: the user sees it for themselves.
    private func onScreen(_ root: AgentRef) -> Bool {
        engine.appActive && [openRef, besideRef].contains { ref in ref.map { self.root(of: $0) == root } ?? false }
    }

    private func announce(_ ask: AgentAsk) {
        let root = AgentRef(computer: ask.computerId, agent: ask.rootAgentId)
        guard !onScreen(root) else { return }
        let title = record(root)?.title ?? ask.agentTitle ?? ""
        engine.env.notify(LiveNotification(chatID: chat(of: root) ?? "", title: title, kind: .approval,
                                           account: key, agent: root))
    }

    /// A turn that ended. A session a chat started is announced by that chat's reply, which the
    /// server has it write when the session ends.
    private func ended(_ ref: AgentRef, failed: Bool) {
        guard !onScreen(ref) else { return }
        Task { [weak self] in
            guard let self else { return }
            // One just made may not have been asked about.
            if !linksAsked.contains(ref) { await readLinks() }
            guard !closed, !lapsed, !onScreen(ref), chat(of: ref) == nil, let record = record(ref),
                  record.parentId == nil else { return }
            engine.env.notify(LiveNotification(chatID: "", title: record.title, kind: failed ? .failed : .reply,
                                               account: key, agent: ref))
        }
    }

    // MARK: State

    private func mark(_ record: AgentRecord, _ ref: AgentRef) -> AgentRow.Mark {
        guard isOnline(ref.computer) else { return .none }
        if record.treeState?.known == .waiting_approval
            || asks[ref.computer]?.contains(where: { $0.rootAgentId == ref.agent }) == true { return .needsYou }
        switch record.treeState?.known {
        case .running: return .working
        case .error: return .failed
        default: return .none
        }
    }

    func rows() -> [AgentRow] {
        var out: [AgentRow] = []
        for machine in machines {
            guard let tree = trees[machine.id] else { continue }
            for record in tree.agents.values where record.parentId == nil {
                let ref = AgentRef(computer: machine.id, agent: record.id)
                guard linksFailed || linksAsked.contains(ref), !isHidden(ref) else { continue }
                var row = AgentRow(id: ref, title: record.title, computer: machine.name,
                                   folder: tree.folder(record.workspaceId).map { AgentFolder.label($0.name) } ?? "", folderID: record.workspaceId,
                                   updated: record.updatedAt?.date, mark: mark(record, ref), chatID: chat(of: ref))
                row.chatArchived = row.chatID.map(archivedChats.contains) ?? false
                row.canKeep = ownership && row.chatID != nil
                if let starter = record.startedBy {
                    row.startedBy = AgentRef(computer: starter.computerId ?? machine.id, agent: starter.agentId)
                }
                out.append(row)
            }
        }
        return out.sorted {
            let a = $0.updated ?? .distantPast, b = $1.updated ?? .distantPast
            return a != b ? a > b : ($0.id.computer, $0.id.agent) < ($1.id.computer, $1.id.agent)
        }
    }

    private func subRows() -> [AgentSubRow] {
        var out: [AgentSubRow] = []
        for machine in machines {
            guard let tree = trees[machine.id] else { continue }
            let waiting = Set((asks[machine.id] ?? []).map(\.agentId))
            let records = tree.agents.values.filter { $0.parentId != nil }.sorted {
                let a = $0.updatedAt?.date ?? .distantPast, b = $1.updatedAt?.date ?? .distantPast
                return a != b ? a > b : $0.id < $1.id
            }
            for record in records {
                let ref = AgentRef(computer: machine.id, agent: record.id), top = root(of: ref)
                // A sub-agent goes with its session, which stays listed while on screen.
                let putAway = chat(of: top).map(archivedChats.contains) == true && self.record(top).map {
                    let mark = self.mark($0, top)
                    return mark != .working && mark != .needsYou
                } == true && openRef.map { root(of: $0) } != top
                if isHidden(ref) || putAway { continue }
                var mark = AgentRow.Mark.none
                if isOnline(machine.id) {
                    switch record.state.known {
                    case .running: mark = .working
                    case .waiting_approval: mark = .needsYou
                    case .error: mark = .failed
                    default: break
                    }
                    if waiting.contains(record.id) { mark = .needsYou }
                }
                out.append(AgentSubRow(id: AgentRef(computer: machine.id, agent: record.id), title: record.title,
                                       folderID: record.workspaceId,
                                       parent: AgentRef(computer: machine.id, agent: record.parentId ?? ""), mark: mark))
            }
        }
        return out
    }

    var state: AgentsState {
        var out = AgentsState()
        out.notice = notice
        if lapsed {
            out.phase = .signInAgain
            // Where the user is stays; nothing of it is shown.
            out.open = openRef.map(AgentSession.init(ref:))
            out.beside = besideRef.map(AgentSession.init(ref:))
            out.open?.link = .offline
            out.beside?.link = .offline
            out.chatSessions = Dictionary(uniqueKeysWithValues: watched.map { ($0, AgentChatSession(state: .signInAgain)) })
            return out
        }
        out.phase = phase
        out.others = others.map(Self.listed)
        guard phase != .hidden else { return out }
        out.computers = machines.map { machine in
            let tree = trees[machine.id]
            var computer = Self.listed(machine)
            computer.folders = tree?.folders.map {
                AgentFolder(id: $0.id, name: AgentFolder.label($0.name), path: $0.path, isGitRepo: $0.isGitRepo != false,
                            branch: $0.branch, worktreeOf: $0.worktreeOf)
            } ?? []
            computer.reading = computer.status == .online && tree?.loaded != true && tree?.failed != true
            computer.abilities = Self.abilities(machine)
            let detail = machine.agents?.detail
            // An older galopin says `terminal` where the desktop app runs it.
            computer.runMode = detail?.runMode == "terminal" && machine.galopin?.upgrade?.how == "desktop_app"
                ? "desktop_app" : detail?.runMode
            if machine.enrollAgain == nil, detail?.credential == "expired" { computer.signInCommand = "galopin auth login" }
            computer.failed = tree?.failed ?? false
            computer.galopin = machine.galopin?.info
            return computer
        }
        out.sessions = rows()
        out.subagents = subRows()
        for row in out.sessions {
            guard let chat = row.chatID else { continue }
            // As on the web, a chat says that a session of it works or needs the user. A failed one says
            // so on its own row and card, where the reason is: the chat itself did not fail.
            switch row.mark {
            case .needsYou: out.chatMarks[chat] = .needsYou
            case .working where out.chatMarks[chat] == nil: out.chatMarks[chat] = .working
            default: break
            }
        }
        out.chatSessions = chatSessions()
        out.open = openRef.flatMap { views[$0] }.map(session)
        out.beside = besideRef.flatMap { views[$0] }.map(session)
        out.changes = changes
        out.start = draft
        return out
    }
}
#endif
