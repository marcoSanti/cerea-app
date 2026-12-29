#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Connectors: the tool servers of the user's chats, and the user's computers that offer them.
@MainActor
@Observable
public final class ConnectorsPageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var connectors: [ConnectorInfo] = []
    /// Empty where connectors on computers are not offered.
    public private(set) var computers: [ComputerListing] = []
    /// What the last action on a connector or computer was refused with, by its id.
    public private(set) var problems: [String: LiveProblem] = [:]
    /// The ids an action is running for.
    public private(set) var busy: Set<String> = []
    /// Waiting for the browser.
    public private(set) var signingIn: Set<String> = []
    /// Those read in full for their detail.
    public private(set) var details: [String: ConnectorInfo] = [:]
    /// Where the user opened a page in a computer's browser.
    public private(set) var openedBrowser: String?

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private let pacing: Pacing
    @ObservationIgnored private var waits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var wanted: [String: Bool] = [:]
    /// The switches the server took, with the number of the latest read at that time.
    @ObservationIgnored private var confirmed: [String: (on: Bool, during: Int)] = [:]
    @ObservationIgnored private var reads = 0
    /// How long the browser has to come back.
    static let signInLimit: TimeInterval = 300

    public init(_ context: PageContext, pacing: Pacing = .real) {
        self.context = context; self.pacing = pacing
    }

    /// The computers' own section, and whether another computer can be added to it.
    public var computersOffered: Bool { context.revision >= 2 && (canAddComputer || !computers.isEmpty) }
    public var canAddComputer: Bool { context.revision >= 2 && context.has("localConnectors") }
    /// The browser extension came with the servers of API revision 3, and needs connectors on computers.
    public var browserExtensionOffered: Bool { canAddComputer && context.revision >= 3 && context.has("browser") }
    private var mayHaveComputers: Bool {
        context.revision >= 2 && ["localConnectors", "browser", "agents"].contains(where: context.has)
    }

    public func load() async {
        reads += 1
        let read = reads
        if case .failed = phase { phase = .loading }
        let client = context.client, context = context
        if let answer = await context.attempt({ try await context.all { try await client.connectorInfos(cursor: $0) } }),
           read == reads {
            switch answer {
            case .success(let found):
                // A switch on its way stays as the user set it.
                connectors = found.map { item in
                    // Also one confirmed while this list was on its way.
                    let late = confirmed[item.id].flatMap { $0.during >= read ? $0.on : nil }
                    guard let on = wanted[item.id] ?? late else { return item }
                    var copy = item
                    copy.enabled = on
                    return copy
                }
                phase = .loaded
            case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
            }
        }
        if mayHaveComputers,
           let answer = await context.attempt({ try await context.all { try await client.computerListings(cursor: $0) } }),
           read == reads {
            switch answer {
            case .success(let found): computers = found
            // Not offered by this server.
            case .failure(.gone): computers = []
            case .failure: break
            }
        }
    }

    public func connector(_ id: String) -> ConnectorInfo? { connectors.first { $0.id == id } }

    /// The user's own first, then those provided. Those on computers are listed by computer.
    public var own: [ConnectorInfo] { connectors.filter { $0.kind == "personal" } }
    public var provided: [ConnectorInfo] { connectors.filter { $0.kind != "personal" && $0.kind != "computer" } }

    private func dismiss(_ id: String) { problems[id] = nil }

    // MARK: On and off

    /// Shown at once, taken back if refused. A computer's asks for a recent sign-in to be turned on.
    public func setEnabled(_ id: String, _ on: Bool) {
        guard let i = connectors.firstIndex(where: { $0.id == id }), connectors[i].locked != true else { return }
        dismiss(id)
        connectors[i].enabled = on
        let running = wanted[id] != nil
        wanted[id] = on
        guard !running else { return }
        Task { await send(id, before: !on) }
    }

    private func send(_ id: String, before: Bool) async {
        var held = before
        var undone = false
        while let on = wanted[id] {
            // Returns once a sign-in it asks for is over: the choice is sent after that.
            let outcome = await context.attemptSignedIn { [context] in
                _ = try await context.client.setConnector(id, enabled: on)
            }
            switch outcome {
            case .done:
                held = on
                confirmed[id] = (on, reads)
                if wanted[id] == on { wanted[id] = nil }
            case .failed(let problem):
                // A newer choice is still to be tried: its answer counts.
                if wanted[id] == on {
                    wanted[id] = nil
                    problems[id] = problem
                    undone = true
                }
            case .cancelled:
                wanted[id] = nil
                undone = true
            }
        }
        if undone, let i = connectors.firstIndex(where: { $0.id == id }) {
            connectors[i].enabled = held
            // What the server has counts, whatever became of the request.
            await load()
        }
        context.choicesChanged()
    }

    // MARK: One connector

    public func readDetail(_ id: String) async {
        dismiss(id)
        let answer = await context.attempt { try await context.client.connectorInfo(id) }
        switch answer {
        case .success(let found): details[id] = found
        case .failure(let problem): problems[id] = problem
        case nil: break
        }
    }

    /// Runs an action on one connector and keeps what it answers.
    private func act(_ id: String, _ action: @escaping @Sendable (CereaClient) async throws -> ConnectorInfo?) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        dismiss(id)
        let client = context.client
        guard let answer = await context.attempt({ try await action(client) }) else { return false }
        switch answer {
        case .success(let found):
            if let found { details[id] = found }
            await load()
            context.choicesChanged()
            return true
        case .failure(let problem):
            problems[id] = problem
            return false
        }
    }

    public func check(_ id: String) async { _ = await act(id) { try await $0.checkConnector(id) } }
    /// Drops the user's sign-in or own key.
    public func signOut(_ id: String) async { _ = await act(id) { try await $0.signOutConnector(id) } }

    /// The user's own key; nil tries the stored one. True when it was taken.
    public func putKey(_ id: String, key: String?) async -> Bool {
        await act(id) { try await $0.putConnectorKey(id, key: key) }
    }

    public func delete(_ id: String) async -> Bool {
        let done = await act(id) { try await $0.deleteConnector(id); return nil }
        if done { details[id] = nil }
        return done
    }

    /// For a `ResourceForm`: adds a new one. The typed secrets are not kept.
    public func add(_ draft: ConnectorDraft) async throws -> ConnectorDraft {
        let made = try await context.client.createConnector(draft)
        details[made.id] = made
        await load()
        context.choicesChanged()
        return ConnectorDraft()
    }

    public func change(_ id: String, _ draft: ConnectorDraft, from before: ConnectorDraft) async throws -> ConnectorDraft {
        try await context.client.changeConnector(id, draft, from: before)
        details[id] = nil
        await load()
        context.choicesChanged()
        var kept = draft
        kept.key = ""
        kept.clientSecret = ""
        kept.noSecret = false
        return kept
    }

    // MARK: Signing in

    /// Opens the connector's own sign-in in the browser and waits for it to be done.
    public func signIn(_ id: String, open: @escaping @MainActor (URL) -> Void) {
        guard waits[id] == nil else { return }
        dismiss(id)
        signingIn.insert(id)
        waits[id] = Task { [weak self] in
            await self?.waitForSignIn(id, open: open)
            if !Task.isCancelled { self?.ended(id) }
        }
    }

    public func cancelSignIn(_ id: String) {
        waits[id]?.cancel()
        ended(id)
    }

    private func ended(_ id: String) {
        waits[id] = nil
        signingIn.remove(id)
    }

    private func waitForSignIn(_ id: String, open: @MainActor (URL) -> Void) async {
        let client = context.client
        guard let answer = await context.attempt({ try await client.signInConnector(id) }), !Task.isCancelled else { return }
        switch answer {
        case .failure(let problem): problems[id] = problem
        case .success(let address):
            guard let url = ComputerEngine.safe(address) else {
                problems[id] = .other
                return
            }
            open(url)
            let turns = Int(Self.signInLimit / 3)
            for _ in 0..<turns {
                do { try await pacing.sleep(3) } catch { return }
                if Task.isCancelled || context.closed { return }
                await load()
                if let now = connector(id), now.status == "ready" {
                    details[id] = nil
                    context.choicesChanged()
                    return
                }
            }
        }
    }

    // MARK: Computers

    public func computer(_ id: String) -> ComputerListing? { computers.first { $0.id == id } }

    /// The connectors a computer offers, as the list has them.
    public func connectors(on computer: ComputerListing) -> [ConnectorInfo] {
        connectors.filter { $0.computer?.id == computer.id }
            .sorted { ($0.computer?.position ?? 0) < ($1.computer?.position ?? 0) }
    }

    private func onComputer(_ id: String, _ action: @escaping @MainActor (CereaClient) async throws -> Void) async {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        dismiss(id)
        let client = context.client
        let outcome = await context.attemptSignedIn { [weak self] in
            try await action(client)
            await self?.load()
            self?.context.choicesChanged()
        }
        if case .failed(let problem) = outcome { problems[id] = problem }
        if outcome != .done { await load() }
    }

    public func confirm(computer id: String) async { await onComputer(id) { try await $0.confirm(computer: id) } }
    /// Also how one that waits is refused.
    public func remove(computer id: String) async { await onComputer(id) { try await $0.remove(computer: id) } }
    public func useForAgents(computer id: String) async { await onComputer(id) { try await $0.setAgentUse(computer: id, true) } }

    public func setBrowserDefault(computer id: String, _ on: Bool) async {
        await onComputer(id) { try await $0.setDefaultBrowser(computer: on ? id : nil) }
    }

    public func openBrowser(computer id: String) async {
        openedBrowser = nil
        await onComputer(id) { [weak self] client in
            try await client.openBrowser(computer: id, address: nil, conversation: nil)
            self?.openedBrowser = id
        }
    }
}
#endif
