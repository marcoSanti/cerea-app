#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Tools, Schedules: the list, and which of the list, a schedule's history or the form is shown.
/// Most calls ask for a sign-in of the last days: `needsSignIn` then offers it.
@MainActor
@Observable
public final class SchedulesModel {
    public enum Route: Equatable {
        case list
        case history(String)
        case editor
    }
    public enum Filter: String, CaseIterable, Sendable { case all, chat, agent }

    public private(set) var schedules: [Schedule] = []
    public private(set) var maxSchedules: Int?
    public private(set) var phase = ListPhase.loading
    public private(set) var needsSignIn = false
    public private(set) var access: ScheduleAccess?
    public private(set) var busy: Set<String> = []
    public private(set) var problem: LiveProblem?
    /// What "Run now" answered.
    public private(set) var ran: ScheduleOccurrence?
    public var filter = Filter.all
    public private(set) var route = Route.list
    public private(set) var editor: ScheduleEditorModel?
    public private(set) var history: ListModel<ScheduleOccurrence>?

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var fixed = false

    public init(_ context: PageContext) { self.context = context }

    public var chatsOffered: Bool { context.has("schedules") }
    public var agentsOffered: Bool { context.has("agentSchedules") }

    public var shown: [Schedule] {
        guard chatsOffered && agentsOffered, filter != .all else { return schedules }
        return schedules.filter { $0.kind.rawValue == filter.rawValue }
    }

    public func schedule(_ id: String) -> Schedule? { schedules.first { $0.id == id } }

    private func guarded<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as SignInError {
            if case .reauthRequired = error { needsSignIn = true }
            throw error
        }
    }

    /// The read goes on when whoever asked for it goes away: it may have superseded another's.
    public func load() async {
        guard !fixed else { return }
        reads += 1
        let read = reads
        await Task { await self.read(read) }.value
    }

    private func read(_ read: Int) async {
        if case .failed = phase { phase = .loading }
        let client = context.client
        let answer = await context.attempt { try await self.guarded { try await client.schedules() } }
        guard read == reads, let answer else { return }
        switch answer {
        case .success(let list):
            schedules = list.items
            maxSchedules = list.maxSchedules
            needsSignIn = false
            phase = .loaded
        case .failure(let failure):
            if phase == .loaded { problem = failure } else { phase = .failed(failure) }
        }
        if chatsOffered, case .success(let found)? = await context.attempt({ try await client.scheduleAccess() }),
           read == reads {
            access = found
        }
    }

    /// Opens the browser for a new sign-in, then reads again.
    public func signInAgain() async {
        let outcome = await context.attemptSignedIn { [weak self] in
            _ = try await self?.context.client.schedules()
        }
        if case .failed(let failure) = outcome { problem = failure }
        await load()
        await history?.load()
    }

    /// Runs a change on one schedule, asking for a sign-in when the server does.
    private func change(_ id: String, _ body: @escaping @MainActor (CereaClient) async throws -> Void) async {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        problem = nil
        let client = context.client
        if case .failed(let failure) = await context.attemptSignedIn({ try await body(client) }) { problem = failure }
        busy.remove(id)
        await load()
    }

    private func replace(_ schedule: Schedule) {
        guard let index = schedules.firstIndex(where: { $0.id == schedule.id }) else { return }
        schedules[index] = schedule
    }

    public func setEnabled(_ id: String, _ on: Bool) async {
        await change(id) { [weak self] client in
            self?.replace(try await client.changeSchedule(id, ["enabled": .bool(on)]))
        }
    }

    public func runNow(_ id: String) async {
        ran = nil
        await change(id) { [weak self] client in
            let run = try await client.runSchedule(id)
            self?.ran = run
        }
        if case .history(id) = route { await history?.load() }
    }

    public func delete(_ id: String) async {
        await change(id) { [weak self] client in
            do { try await client.deleteSchedule(id) } catch let error as APIError where error.code.known == .not_found {}
            self?.schedules.removeAll { $0.id == id }
        }
        if schedule(id) == nil, route == .history(id) { showList() }
    }

    // MARK: Where the page is

    public func showList() {
        route = .list
        editor = nil
        history = nil
        problem = nil
    }

    public func showHistory(_ id: String) {
        editor = nil
        problem = nil
        route = .history(id)
        let client = context.client
        history = ListModel(context) { try await client.scheduleRuns(id, cursor: $0) }
    }

    /// The history of one that the list may not have yet (from the palette or a chat).
    public func open(_ id: String) {
        showHistory(id)
        if schedule(id) == nil { Task { await load() } }
    }

    /// A new one: of the kind the list is filtered to, or one that fits.
    public func new(_ draft: ScheduleDraft? = nil) {
        var made = draft ?? ScheduleDraft(kind: filter == .agent || !chatsOffered ? .agent : .chat)
        if made.kind == .agent && !agentsOffered { made.kind = .chat }
        open(ScheduleEditorModel(context, draft: made, editing: nil, chooseKind: draft == nil && filter == .all))
        history = nil
        problem = nil
        route = .editor
    }

    public func edit(_ schedule: Schedule) {
        open(ScheduleEditorModel(context, draft: ScheduleDraft(schedule), editing: schedule, chooseKind: false))
        history = nil
        problem = nil
        route = .editor
    }

    private func open(_ made: ScheduleEditorModel) {
        made.isOpen = { [weak self, weak made] in made != nil && self?.editor === made }
        made.onSaved = { [weak self, weak made] in
            guard let self else { return }
            if editor === made { await saved() } else { await load() }
        }
        editor = made
    }

    /// The form was saved.
    public func saved() async {
        showList()
        await load()
    }

    #if DEBUG
    /// Filled by hand, for pictures.
    public func fill(_ schedules: [Schedule], phase: ListPhase = .loaded, access: ScheduleAccess? = nil,
                     needsSignIn: Bool = false) {
        fixed = true
        self.schedules = schedules
        maxSchedules = 20
        self.phase = phase
        self.access = access
        self.needsSignIn = needsSignIn
    }
    #endif
}

/// The form of a new or existing schedule, with what its choices are made from.
@MainActor
@Observable
public final class ScheduleEditorModel {
    public struct Choice: Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }
    public struct Computer: Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var online: Bool
        public init(id: String, name: String, online: Bool) { self.id = id; self.name = name; self.online = online }
    }

    public var draft: ScheduleDraft {
        didSet {
            guard !applying else { return }
            if draft.chatPermission != oldValue.chatPermission { chatPermissionTouched = true }
            if draft.permission != oldValue.permission { permissionTouched = true }
            if draft.agentModel != oldValue.agentModel { agentModelTouched = true }
            if draft.computer != oldValue.computer { computerTouched = true }
        }
    }
    public let editing: Schedule?
    /// The form asks what it runs: a new one from the whole list, where both are offered.
    public let chooseKind: Bool

    public private(set) var chatModels: [Choice] = []
    /// The user lets tools act without asking: then a schedule may too.
    public private(set) var mayAllow = false
    public private(set) var access: ScheduleAccess?

    public private(set) var computers: [Computer] = []
    public private(set) var workspaces: [Choice] = []
    public private(set) var sessions: [Choice] = []
    public private(set) var modes: [Choice] = []
    public private(set) var agentModels: [Choice] = []
    public private(set) var loadingComputer = false
    public private(set) var computerProblem: LiveProblem?
    public private(set) var needsSignIn = false

    /// The next runs of the timetable typed, or why it is refused.
    public private(set) var preview: SchedulePreview?
    public private(set) var previewProblem: LiveProblem?

    public private(set) var saving = false
    public private(set) var problem: ScheduleDraft.Problem?
    public private(set) var failure: LiveProblem?

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var computerRead = 0
    @ObservationIgnored private var sessionRead = 0
    @ObservationIgnored private var previewRead = 0
    @ObservationIgnored var pacing = Pacing.real
    @ObservationIgnored private var fixed = false
    /// Whether this form is still the one that is open: nothing is sent for one that is not.
    @ObservationIgnored var isOpen: @MainActor () -> Bool = { true }
    /// The server holds the form. Told from inside the request, also after a new sign-in.
    @ObservationIgnored var onSaved: @MainActor () async -> Void = {}
    @ObservationIgnored private var sent = false
    /// The user's own settings are the starting values of a new form, taken once and never over
    /// what the user chose.
    @ObservationIgnored private var chatDefaulted = false
    @ObservationIgnored private var agentDefaulted = false
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var chatPermissionTouched = false
    @ObservationIgnored private var permissionTouched = false
    @ObservationIgnored private var agentModelTouched = false
    @ObservationIgnored private var computerTouched = false

    private func apply(_ change: () -> Void) {
        applying = true
        change()
        applying = false
    }

    init(_ context: PageContext, draft: ScheduleDraft, editing: Schedule?, chooseKind: Bool) {
        self.context = context
        self.draft = draft
        baseline = draft
        self.editing = editing
        self.chooseKind = chooseKind && context.has("schedules") && context.has("agentSchedules")
    }

    /// What the user wrote or chose would be lost by leaving. What loading fills in does not count.
    public var unsaved: Bool { draft != baseline }
    /// The form as it was opened, with what loading filled in since.
    private var baseline: ScheduleDraft

    /// A value the user did not choose: part of the form as it stands, so leaving it loses nothing.
    private func prefill(_ change: (inout ScheduleDraft) -> Void) {
        apply { change(&draft) }
        change(&baseline)
    }

    public var grantMissing: Bool { access.map { $0.required && !$0.granted } ?? false }
    public var computerOnline: Bool { computers.first { $0.id == draft.computer }?.online == true }

    /// Reads what the form's choices are made from.
    public func load() async {
        guard !fixed else { return }
        let client = context.client
        if context.has("schedules") {
            if case .success(let found)? = await context.attempt({ try await client.scheduleAccess() }) { access = found }
            if case .success(let settings)? = await context.attempt({ try await client.settings() }) {
                mayAllow = settings.toolApprovalPolicy?.known == .alwaysAllow
                // A new one starts at the user's own policy, and is never looser than it.
                if editing == nil && mayAllow && !chatDefaulted && !chatPermissionTouched { prefill { $0.chatPermission = .allow } }
                if !mayAllow { prefill { $0.chatPermission = .ask } }
                chatDefaulted = true
            }
            if case .success(let found)? = await context.attempt({
                try await self.context.all { try await client.models(cursor: $0) }
            }) {
                chatModels = found.filter { $0.unlisted != true }.map { Choice(id: $0.id, name: $0.name) }
            }
        }
        if context.has("agentSchedules") && (draft.kind == .agent || chooseKind) { await loadComputers() }
    }

    private func guarded<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as SignInError {
            if case .reauthRequired = error { needsSignIn = true }
            throw error
        }
    }

    public func loadComputers() async {
        let client = context.client
        let answer = await context.attempt {
            try await self.guarded { try await self.context.all { try await client.agentMachines(cursor: $0) } }
        }
        switch answer {
        case .success(let found):
            needsSignIn = false
            computers = found.filter { $0.pending != true && $0.agents?.used == true }
                .map { Computer(id: $0.id, name: $0.name, online: $0.online) }
        case .failure(let failure): computerProblem = failure
        case nil: return
        }
        if editing == nil {
            // A new one starts from the user's choices for new sessions.
            if !agentDefaulted, case .success(let approval)? = await context.attempt({ try await client.autoApproval() }),
               !agentDefaulted {
                agentDefaulted = true
                if !permissionTouched {
                    switch approval.settings.sessionStartStep {
                    case "deny": prefill { $0.permission = .deny }
                    case "ask": prefill { $0.permission = .ask }
                    case "auto", "allow": prefill { $0.permission = .allow }
                    default: break
                    }
                }
                if !agentModelTouched && draft.agentModel.isEmpty { wantedModel = approval.settings.sessionStartModel }
            }
            if !computerTouched && draft.computer.isEmpty && computers.count == 1 {
                let only = computers[0].id
                prefill { $0.computer = only }
            }
        }
        if !draft.computer.isEmpty { await readComputer() }
    }

    @ObservationIgnored private var wantedModel: String?

    public func signInAgain() async {
        let outcome = await context.attemptSignedIn { [weak self] in
            _ = try await self?.context.client.agentMachines()
        }
        if case .failed(let failure) = outcome { computerProblem = failure }
        needsSignIn = false
        await loadComputers()
    }

    public func choose(computer: String) async {
        guard computer != draft.computer else { return }
        computerTouched = true
        apply {
            draft.computer = computer
            draft.workspace = ""
            draft.session = ""
            draft.mode = ""
            draft.agentModel = ""
            draft.newPath = ""
            draft.workspaceName = ""
        }
        // Another computer, other models.
        agentModelTouched = false
        await readComputer()
    }

    /// The workspaces, modes and models of the computer chosen. One that is offline has nothing to
    /// list; the schedule can still be saved.
    private func readComputer() async {
        computerRead += 1
        let read = computerRead, id = draft.computer
        workspaces = []
        sessions = []
        modes = []
        agentModels = []
        computerProblem = nil
        guard !id.isEmpty, computers.first(where: { $0.id == id })?.online == true else {
            loadingComputer = false
            return
        }
        loadingComputer = true
        let client = context.client
        let answer = await context.attempt {
            let found = try await self.context.all { try await client.workspaces(computer: id, cursor: $0) }
            let engine = (try? await client.agentEngines(computer: id))?.first?.id ?? "opencode"
            let modes = (try? await client.agentModes(computer: id, engine: engine, workspace: nil)) ?? []
            let models = (try? await client.agentModels(computer: id, engine: engine, workspace: nil)) ?? []
            return (found, modes, models)
        }
        guard read == computerRead else { return }
        loadingComputer = false
        switch answer {
        case .success(let (found, modes, models)):
            workspaces = found.map { Choice(id: $0.id, name: $0.name) }
            self.modes = modes.map { Choice(id: $0.id, name: $0.label) }
            agentModels = models.map { Choice(id: $0.id, name: $0.label) }
            if draft.mode.isEmpty && editing == nil {
                let mode = modes.first { $0.id == "plan" }?.id ?? modes.first?.id ?? ""
                prefill { $0.mode = mode }
            }
            if let wantedModel, !agentModelTouched, draft.agentModel.isEmpty, models.contains(where: { $0.id == wantedModel }) {
                prefill { $0.agentModel = wantedModel }
                self.wantedModel = nil
            }
        case .failure(let failure): computerProblem = failure
        case nil: break
        }
        await readSessions()
    }

    public func choose(workspace: String) async {
        draft.workspace = workspace
        draft.session = ""
        draft.workspaceName = workspaces.first { $0.id == workspace }?.name ?? ""
        await readSessions()
    }

    public func choose(session: String) {
        draft.session = session
        draft.sessionName = sessions.first { $0.id == session }?.name ?? ""
    }

    private func readSessions() async {
        sessionRead += 1
        let read = sessionRead, computer = draft.computer, workspace = draft.workspace
        sessions = []
        guard computerOnline, !workspace.isEmpty, !draft.makesWorkspace else { return }
        let client = context.client
        let answer = await context.attempt { try await client.agents(computer: computer, workspace: workspace) }
        guard read == sessionRead, case .success(let page)? = answer else { return }
        // A sub-agent answers to its session, not to a schedule.
        sessions = page.items.filter { $0.parentId == nil }.map { Choice(id: $0.id, name: $0.title) }
    }

    /// The next three runs, a moment after the last change.
    public func refreshPreview() async {
        guard !fixed else { return }
        previewRead += 1
        let read = previewRead
        do { try await pacing.sleep(0.3) } catch { return }
        guard read == previewRead else { return }
        let client = context.client, recurrence = draft.recurrence, zone = draft.timezone
        let answer = await context.attempt { try await client.previewSchedule(recurrence, timezone: zone) }
        guard read == previewRead else { return }
        switch answer {
        case .success(let found): preview = found; previewProblem = nil
        case .failure(let failure): preview = nil; previewProblem = failure
        case nil: break
        }
    }

    /// True when the server holds the form. A new workspace is made first, and kept if the schedule
    /// is then refused, so that trying again makes no second one.
    @discardableResult
    public func save() async -> Bool {
        guard !saving else { return false }
        problem = draft.problem(grantMissing: grantMissing)
        failure = nil
        guard problem == nil else { return false }
        saving = true
        defer { saving = false }
        sent = false
        let client = context.client
        let outcome = await context.attemptSignedIn { [weak self] in
            // Also before the request is sent again, after a sign-in: the form may be gone.
            guard let self, isOpen() else { throw CancellationError() }
            if draft.kind == .agent && draft.makesWorkspace {
                let made = try await client.addWorkspace(computer: draft.computer,
                                                         path: draft.newPath.trimmingCharacters(in: .whitespaces),
                                                         title: draft.newTitle.trimmingCharacters(in: .whitespaces))
                workspaces.append(Choice(id: made.id, name: made.name))
                draft.workspace = made.id
                draft.workspaceName = made.name
                guard isOpen() else { throw CancellationError() }
            }
            var body = draft.body
            if let editing {
                _ = try await client.changeSchedule(editing.id, body)
            } else {
                // No end is the absence of the field, when making one.
                if body["maxOccurrences"] == .null { body["maxOccurrences"] = nil }
                _ = try await client.createSchedule(body)
            }
            sent = true
            await onSaved()
        }
        if case .failed(let problem) = outcome { failure = problem }
        return sent
    }

    #if DEBUG
    /// Filled by hand, for pictures.
    public func fill(chatModels: [Choice] = [], mayAllow: Bool = false, access: ScheduleAccess? = nil,
                     computers: [Computer] = [], workspaces: [Choice] = [], modes: [Choice] = [],
                     preview: SchedulePreview? = nil, problem: ScheduleDraft.Problem? = nil) {
        fixed = true
        self.chatModels = chatModels
        self.mayAllow = mayAllow
        self.access = access
        self.computers = computers
        self.workspaces = workspaces
        self.modes = modes
        self.preview = preview
        self.problem = problem
    }
    #endif
}
#endif
