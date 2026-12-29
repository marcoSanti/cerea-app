#if os(macOS) || os(Linux)
import Foundation

/// A followed session as it is now.
public struct AgentFollowSnapshot: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case connecting
        case live
        /// The connection is lost, or the computer is offline: what is shown is the last heard.
        case offline
        /// The server wants a recent sign-in. Nil when the stream said so: any request then says how.
        case lapsed(Reauthentication?)
        /// There is no such session any more.
        case gone
        /// It stopped for good: an `APIError` or a `SignInError`.
        case failed(FollowFailure)
    }

    /// What can be shown: whole, never half way through a `reset`.
    public var fold: TimelineFold
    public var phase: Phase
}

/// Follows one session over as many connections as it takes. At most 30 states a second.
public actor AgentFollower {
    private static let interval: TimeInterval = 1.0 / 30
    /// The stream's own: a heartbeat every 2 seconds.
    static let silence: TimeInterval = 15
    /// The server reads the session from the computer before it answers.
    static let headerWait: TimeInterval = 90

    private let client: CereaClient
    private let ref: AgentRef
    private let pacing: Pacing
    private var fold: TimelineFold
    private var shown: TimelineFold
    private var phase = AgentFollowSnapshot.Phase.connecting
    private var lapsed = false
    private var continuation: AsyncStream<AgentFollowSnapshot>.Continuation?
    private var lastSent: TimeInterval?
    private var waiting: Task<Void, Never>?
    /// The connection's, for the tests.
    private(set) var transport: StreamTransport?

    /// `fold`: what an earlier follower of this session held, to resume from.
    public init(client: CereaClient, ref: AgentRef, fold: TimelineFold = TimelineFold(), pacing: Pacing = .real) {
        self.client = client
        self.ref = ref
        self.pacing = pacing
        // One cut off half way through a `reset` starts over.
        self.fold = fold.rebuilding ? TimelineFold() : fold
        shown = self.fold
    }

    /// The states, newest kept. Call it once. It ends when trying again cannot help, or when the
    /// reading task is cancelled.
    public nonisolated func states() -> AsyncStream<AgentFollowSnapshot> {
        AsyncStream(AgentFollowSnapshot.self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            let ticket = client.replyStreams.ticket()
            let task = Task { await self.run(continuation, ticket: ticket) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Reads the page before what is held.
    public func loadEarlier() async throws {
        guard fold.hasMore, let asked = fold.before else { return }
        let page = try await client.agentMessages(ref, before: asked)
        if fold.prepend(page, asked: asked) { send() }
    }

    private func run(_ out: AsyncStream<AgentFollowSnapshot>.Continuation, ticket: Int) async {
        guard continuation == nil else { return out.finish() }
        continuation = out
        let transport = StreamTransport(trust: client.session.trust)
        self.transport = transport
        let places = client.replyStreams
        var placed = false
        defer {
            if placed { places.give() }
            transport.invalidate()
            waiting?.cancel()
            out.finish()
        }
        send()
        let connection = EventConnection(client: client, transport: transport, pacing: pacing)
        var failures = 0
        while !Task.isCancelled {
            if placed { placed = places.keep(ticket) }
            if !placed {
                if !places.tryTake() {
                    phase = .offline; send()
                    do { try await places.take(ticket) } catch { return }
                }
                placed = true
            }
            fold.connecting()
            let before = fold.lastEventID
            let started = pacing.uptime()
            let call = CereaClient.Call(path: ["agents", "events"],
                                        query: [("computerId", ref.computer), ("agentId", ref.agent)])
            let end = await connection.run(call, lastEventID: before, silence: Self.silence,
                                           headers: Self.headerWait) { event in
                await self.take(event)
            }
            if Task.isCancelled { return }
            if lapsed { return finish(.lapsed(nil)) }
            // Progress starts the backoff over; a stream that only repeats itself does not.
            if fold.lastEventID != before || pacing.uptime() - started >= 30 { failures = 0 }

            var wait: TimeInterval?
            switch end {
            case .refused(let error):
                if case .reauthRequired(let renewal)? = error as? SignInError { return finish(.lapsed(renewal)) }
                switch (error as? APIError)?.code.known {
                case .computer_offline: phase = .offline; send()
                case .not_found, .gone: return finish(.gone)
                default: return finish(.failed(FollowFailure(error)))
                }
            case .unreachable(let asked, _):
                wait = asked
                phase = .offline; send()
            case .silent, .broken: phase = .connecting; send()
            // The server ends one now and then.
            case .closed, .done: break
            }
            switch end {
            case .closed, .done: break
            default: places.give(); placed = false
            }
            do { try await pacing.sleep(pacing.delay(asked: wait, attempt: failures)) } catch { return }
            failures += 1
        }
    }

    private func take(_ event: ServerSentEvent) -> Bool {
        switch fold.apply(event) {
        case .lapsed:
            lapsed = true
            return false
        case .ignored: return true
        case .changed:
            // `ready` shows what there is at once.
            if fold.loaded, !fold.rebuilding {
                phase = .live
                publish()
            }
            return true
        }
    }

    /// Now, or when the interval since the last one is over.
    private func publish() {
        if waiting != nil { return }
        // Never more than the interval, should an injected clock go back.
        let left = lastSent.map { min(Self.interval, Self.interval - (pacing.uptime() - $0)) } ?? 0
        if left <= 0 { return send() }
        let sleep = pacing.sleep
        waiting = Task {
            do { try await sleep(left) } catch { return }
            self.flush()
        }
    }

    private func flush() {
        guard waiting != nil, !Task.isCancelled else { return }
        waiting = nil
        send()
    }

    private func send() {
        waiting?.cancel(); waiting = nil
        if !fold.rebuilding { shown = fold }
        if shown.loaded { lastSent = pacing.uptime() }
        continuation?.yield(AgentFollowSnapshot(fold: shown, phase: phase))
    }

    private func finish(_ end: AgentFollowSnapshot.Phase) {
        phase = end
        send()
    }
}
#endif
