#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What a delete does with the sessions the chats started.
public struct SessionsDecision: Equatable, Sendable {
    /// What is sent as `agents`; nil when there was nothing to ask.
    public var agents: AgentSessionsChoice?
    /// The sessions the user was shown.
    public var items: [StartedAgent]
    public init(agents: AgentSessionsChoice? = nil, items: [StartedAgent] = []) {
        self.agents = agents; self.items = items
    }
    public static let nothing = SessionsDecision()

    /// The shown sessions that go with these chats or projects; all of them when neither is named.
    func going(chats: [String]? = nil, projects: [String]? = nil) -> [AgentRef] {
        guard agents == .delete else { return [] }
        return items.filter { item in
            chats?.contains(item.conversationId ?? "") ?? projects?.contains(item.projectId ?? "") ?? true
        }.map { AgentRef(computer: $0.computerId, agent: $0.agentId) }
    }

    /// Deleting was chosen after a check that failed: any session may go.
    var unlisted: Bool { agents == .delete && items.isEmpty }
}

/// The question a delete dialog asks about the sessions that the chats started, as the web's does.
@MainActor
@Observable
public final class StartedSessionsQuestion {
    public enum Phase: Equatable, Sendable { case loading, ready, failed }

    public private(set) var phase = Phase.ready
    public private(set) var items: [StartedAgent] = []
    /// The one tick. On when the check failed: nothing is deleted that was not shown.
    public var keep = false
    /// The check has taken long enough to say so.
    public private(set) var slow = false

    @ObservationIgnored private let context: PageContext?
    @ObservationIgnored private let scope: StartedScope
    @ObservationIgnored private let limit: TimeInterval
    @ObservationIgnored private let patience: TimeInterval
    @ObservationIgnored private var asking = false

    /// Nothing is asked without an account, on an older server or without agents.
    public init(_ context: PageContext?, _ scope: StartedScope, limit: TimeInterval = 12, patience: TimeInterval = 0.3) {
        self.context = context
        // A chat that is still being made is not on the server, and its id would refuse the request.
        self.scope = if case .chats(let ids) = scope { .chats(ids.filter { !$0.hasPrefix("new-") }) } else { scope }
        self.limit = limit
        self.patience = patience
        if let context, context.revision >= CereaClient.ownedSessionsRevision, context.has("agents"),
           !self.scope.parts.isEmpty { phase = .loading }
    }

    public var checking: Bool { phase == .loading }

    public var decision: SessionsDecision {
        guard phase == .failed || (phase == .ready && !items.isEmpty) else { return .nothing }
        return SessionsDecision(agents: keep ? .keep : .delete, items: items)
    }

    public func check() async {
        guard phase == .loading, !asking, let context else { return }
        asking = true
        defer { asking = false }
        let wait = Task { [weak self, patience] in
            try? await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            if !Task.isCancelled { self?.slow = true }
        }
        defer { wait.cancel() }
        let client = context.client, parts = scope.parts, limit = limit
        switch await context.attempt({ try await Self.read(client, parts, limit: limit) }) {
        case .success(let found):
            items = found
            phase = .ready
        case .failure:
            keep = true
            phase = .failed
        case nil: break
        }
    }

    private struct TooSlow: Error {}

    /// All parts at once, with one limit for all of them.
    private nonisolated static func read(_ client: CereaClient, _ parts: [StartedScope],
                                         limit: TimeInterval) async throws -> [StartedAgent] {
        try await withThrowingTaskGroup(of: (Int, [StartedAgent]).self) { group in
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(limit * 1e9))
                throw TooSlow()
            }
            for (at, part) in parts.enumerated() {
                group.addTask { (at, try await client.startedAgents(part)) }
            }
            var found: [Int: [StartedAgent]] = [:]
            while found.count < parts.count, let (at, items) = try await group.next() { found[at] = items }
            group.cancelAll()
            return parts.indices.flatMap { found[$0] ?? [] }
        }
    }
}

extension PageContext {
    /// Runs a delete that takes sessions with it: they leave the lists while it runs and come back
    /// when it fails. A wanted recent sign-in is asked for.
    func deleting(_ sessions: SessionsDecision, going: [AgentRef],
                  _ body: @escaping @MainActor () async throws -> Void) async -> Outcome {
        let agents = engine?.agents
        let outcome = await attemptSignedIn {
            agents?.hide(going)
            do { try await body() } catch {
                agents?.settle(going, deleted: false)
                throw error
            }
        }
        if outcome == .done { agents?.settle(going, deleted: true, unlisted: sessions.unlisted) }
        return outcome
    }
}
#endif
