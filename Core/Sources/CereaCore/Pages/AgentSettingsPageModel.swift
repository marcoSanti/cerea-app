#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Agents: what a session on Auto may do without asking, the connectors agents may use,
/// and what the reviewer decided. The server asks for a sign-in of the last days for all of it.
@MainActor
@Observable
public final class AgentSettingsPageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var approval: AutoApproval?
    public private(set) var form: ResourceForm<AutoApprovalDraft>?
    public private(set) var test: AutoApprovalTest?
    public private(set) var testing = false
    public private(set) var testProblem: LiveProblem?

    public private(set) var connectors: AgentConnectorChoices?
    public private(set) var connectorProblem: LiveProblem?
    public private(set) var savingConnectors = false

    public private(set) var reviewerFailing = false
    /// The sign-in is too old for agents: the browser is needed again.
    public private(set) var needsSignIn = false

    // The reviewer's log.
    public private(set) var log: [ReviewLogEntry] = []
    public private(set) var logPhase = ListPhase.loading
    public private(set) var logCursor: String?
    public private(set) var logReadingMore = false
    /// Why older entries did not come. What is listed stays.
    public private(set) var logMoreProblem: LiveProblem?
    public private(set) var logComputers: [String: String] = [:]
    public var logComputer = ""
    public var logOutcome = ""
    public var logKind = ""
    @ObservationIgnored private var logRead = 0
    /// Raised by each save, so that a read that was on its way then is not taken.
    @ObservationIgnored private var approvalSaves = 0
    @ObservationIgnored private var connectorSaves = 0

    @ObservationIgnored public let context: PageContext
    public var settings: SettingsStore { context.userSettings }

    public init(_ context: PageContext) { self.context = context }

    /// Notes a sign-in that is too old, on the way past.
    private func guarded<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as SignInError {
            if case .reauthRequired = error { needsSignIn = true }
            throw error
        }
    }

    private func read() async throws {
        let client = context.client
        let saves = approvalSaves
        let found = try await guarded { try await client.autoApproval() }
        needsSignIn = false
        if saves != approvalSaves { return }
        approval = found
        if let form { form.reload(AutoApprovalDraft(found)) { $0.follow($1, from: $2) } }
        else { form = ResourceForm(context, AutoApprovalDraft(found)) }
        phase = .loaded
    }

    private func readConnectors() async {
        let client = context.client
        let saves = connectorSaves
        let answer = await context.attempt { try await self.guarded { try await client.agentConnectors() } }
        if saves != connectorSaves { return }
        switch answer {
        case .success(let found): connectors = found; connectorProblem = nil
        case .failure(let problem): connectorProblem = problem
        case nil: break
        }
    }

    public func load() async {
        if case .failed = phase { phase = .loading }
        if settings.settings == nil { Task { await settings.load() } }
        switch await context.attempt({ try await self.read() }) {
        case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
        default: break
        }
        await readConnectors()
        if phase == .loaded,
           case .success(let failing)? = await context.attempt({ try await context.client.autoApprovalDegraded() }) {
            reviewerFailing = failing
        }
    }

    /// Opens the browser for a new sign-in, then reads again.
    public func signInAgain() async {
        let outcome = await context.attemptSignedIn {
            try await self.read()
            await self.readConnectors()
            if self.logPhase != .loaded { await self.readLog() }
        }
        if case .failed(let problem) = outcome, phase != .loaded { phase = .failed(problem) }
    }

    public func save() async {
        guard let form, form.value.valid else { return }
        let client = context.client
        let saved = form.saved
        await form.save { draft in
            let now = try await self.guarded { try await client.setAutoApproval(draft, since: saved) }
            self.approvalSaves += 1
            self.approval = now
            return AutoApprovalDraft(now)
        }
    }

    public func runTest() async {
        guard let draft = form?.value, !testing else { return }
        testing = true
        defer { testing = false }
        test = nil
        testProblem = nil
        let client = context.client
        switch await context.attempt({ try await self.guarded { try await client.testAutoApproval(draft) } }) {
        case .success(let found): test = found
        case .failure(let problem): testProblem = problem
        case nil: break
        }
    }

    public func allows(_ key: String) -> Bool { connectors?.selected.contains(key) == true }

    public func setAllowed(_ key: String, _ on: Bool) async {
        guard let before = connectors, !savingConnectors else { return }
        var keys = before.selected.filter { $0 != key }
        if on { keys.append(key) }
        connectors?.selected = keys
        await sendConnectors(before) { [keys] in try await $0.setAgentConnectors(keys: keys) }
    }

    public func setAppsToo(_ on: Bool) async {
        guard let before = connectors, !savingConnectors else { return }
        connectors?.appsToo = on
        await sendConnectors(before) { try await $0.setAgentConnectors(appsToo: on) }
    }

    private func sendConnectors(_ before: AgentConnectorChoices,
                                _ send: @escaping @Sendable (CereaClient) async throws -> Void) async {
        savingConnectors = true
        // A read that returns while this is on its way, or began before it was taken, is old.
        connectorSaves += 1
        defer { connectorSaves += 1; savingConnectors = false }
        connectorProblem = nil
        let client = context.client
        if case .failure(let problem)? = await context.attempt({ try await self.guarded { try await send(client) } }) {
            connectors = before
            connectorProblem = problem
        }
    }

    // MARK: The reviewer's log

    public func readLog(more: Bool = false) async {
        if more, logCursor == nil || logReadingMore { return }
        logRead += 1
        let read = logRead, client = context.client
        let computer = logComputer.isEmpty ? nil : logComputer
        let outcome = logOutcome.isEmpty ? nil : logOutcome
        let kind = logKind.isEmpty ? nil : logKind
        let cursor = more ? logCursor : nil
        if !more { logPhase = .loading; log = []; logCursor = nil }
        logReadingMore = more
        logMoreProblem = nil
        let answer = await context.attempt {
            try await self.guarded { try await client.reviewLog(computer: computer, outcome: outcome, kind: kind, cursor: cursor) }
        }
        guard read == logRead else { return }
        logReadingMore = false
        switch answer {
        case .success(let page):
            log += page.items
            logCursor = page.nextCursor
            logPhase = .loaded
            for entry in page.items { logComputers[entry.computerId] = entry.computerName ?? entry.computerId }
        case .failure(let problem): if more { logMoreProblem = problem } else { logPhase = .failed(problem) }
        case nil: break
        }
    }
}
#endif
