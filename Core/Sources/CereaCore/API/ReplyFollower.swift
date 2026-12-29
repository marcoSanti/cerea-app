import Foundation

/// A reply as it is now.
public struct ReplySnapshot: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Connected, or connecting for the first time.
        case following
        /// The connection is lost; what is shown is the last heard.
        case reconnecting
        case finished(Open<ReplyStatus>)
        /// It stopped for good: an `APIError` or a `SignInError`.
        case failed(FollowFailure)
    }

    public var messageID: String
    public var parts: [MessagePart]
    public var updates: [ReplyUpdate]
    public var lastEventNumber: Int
    public var phase: Phase
    public var drafts: [ReplyDraft] = []
}

/// Why a follower gave up.
public struct FollowFailure: Sendable, Equatable {
    public var signIn: SignInError?
    public var api: APIError?
    init(_ error: any Error) {
        signIn = error as? SignInError
        api = error as? APIError
        if signIn == nil, api == nil { api = APIError.unreadable(status: 0) }
    }
}

/// Follows one reply over as many connections as it takes. Deltas are gathered: at most 30 states a
/// second, the first and the last at once.
public actor ReplyFollower {
    private static let interval: TimeInterval = 1.0 / 30
    /// How long a replay that is still shorter than what is shown is held back.
    private static let replayHold: TimeInterval = 0.5

    private let client: CereaClient
    private let conversationID: String
    private let messageID: String
    private let pacing: Pacing

    private var fold: ReplyFold
    /// What was last handed out, which a replay must not visibly undo.
    private var shown: ReplyFold
    private var status: Open<ReplyStatus>?
    private var phase = ReplySnapshot.Phase.following
    private var continuation: AsyncStream<ReplySnapshot>.Continuation?
    private var lastSent: TimeInterval?
    private var waiting: Task<Void, Never>?
    private var holding: Task<Void, Never>?
    /// The number the replay has to pass for the hold to end.
    private var heldAt = 0
    /// The connection's, for the tests.
    private(set) var transport: StreamTransport?
    var flushIsPending: Bool { waiting != nil }

    /// `message` as the list gave it: a reply, finished or not.
    public init(client: CereaClient, conversationID: String, message: Message, pacing: Pacing = .real) {
        self.client = client
        self.conversationID = conversationID
        messageID = message.id
        self.pacing = pacing
        fold = ReplyFold(message: message)
        shown = fold
        status = message.isUnfinished ? nil : (message.status ?? Open(.done))
    }

    /// The states, newest kept: a slow reader skips the ones between. Call it once. Stops when the
    /// reply is over, when it cannot go on, or as soon as the reading task is cancelled.
    /// A client has 7 streams for replies; one without waits as `reconnecting`, the last asked first.
    public nonisolated func states() -> AsyncStream<ReplySnapshot> {
        AsyncStream(ReplySnapshot.self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            let ticket = client.replyStreams.ticket()
            let task = Task { await self.run(continuation, ticket: ticket) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ out: AsyncStream<ReplySnapshot>.Continuation, ticket: Int) async {
        guard continuation == nil else { return out.finish() }
        continuation = out
        let transport = StreamTransport(trust: client.session.trust)
        self.transport = transport
        let places = client.replyStreams
        var placed = false
        defer {
            if placed { places.give() }
            transport.invalidate()
            waiting?.cancel(); holding?.cancel()
            out.finish()
        }
        send()
        if let status { return finish(.finished(status)) }

        let connection = EventConnection(client: client, transport: transport, pacing: pacing)
        var failures = 0
        var expiries = 0
        while !Task.isCancelled {
            if placed { placed = places.keep(ticket) }
            if !placed {
                if !places.tryTake() {
                    phase = .reconnecting; send()
                    do { try await places.take(ticket) } catch { return }
                }
                placed = true
            }
            fold.dropDrafts()
            let before = fold.lastEventNumber
            let started = pacing.uptime()
            let call = CereaClient.Call(path: ["conversations", conversationID, "messages", messageID, "events"],
                                        query: [("after", String(before))])
            let expired = Flag()
            let end = await connection.run(call, lastEventID: String(before)) { event in
                await self.take(event, expired: expired)
            }
            holding?.cancel(); holding = nil
            // A replay cut short is not sent later by a flush that waits.
            if !fold.covers(shown) { waiting?.cancel(); waiting = nil }
            if Task.isCancelled { return }
            if let status { return finish(.finished(status)) }
            // Progress starts the backoff over; a stream that only repeats itself does not.
            if fold.lastEventNumber > before || pacing.uptime() - started >= 30 { failures = 0 }

            var wait: TimeInterval?
            switch end {
            case .refused(let error): return finish(.failed(FollowFailure(error)))
            case .unreachable(let asked, _):
                wait = asked
                phase = .reconnecting; send()
            case .silent, .broken: phase = .reconnecting; send()
            case .closed, .done: break
            }
            if expired.value {
                expiries += 1
                do {
                    try await readAgain()
                } catch let error as APIError where error.status != 429 && error.status < 500 {
                    return finish(.failed(FollowFailure(error)))
                } catch let error as SignInError {
                    switch error {
                    case .unavailable, .storage: break
                    default: return finish(.failed(FollowFailure(error)))
                    }
                } catch {}
                if let status { return finish(.finished(status)) }
                if expiries == 1 { continue }
                failures = max(failures, expiries - 1)
            }
            // Across a planned close the place is kept, so that an older one does not take it.
            // With the connection lost, others may use it meanwhile.
            switch end {
            case .closed, .done: break
            default: places.give(); placed = false
            }
            do { try await pacing.sleep(pacing.delay(asked: wait, attempt: failures)) } catch { return }
            failures += 1
        }
    }

    private final class Flag: @unchecked Sendable { var value = false }

    /// The message as stored, after the log no longer reaches back far enough.
    private func readAgain() async throws {
        let message = try await client.message(conversation: conversationID, id: messageID)
        fold = ReplyFold(message: message)
        shown = fold
        if !message.isUnfinished { status = message.status ?? Open(.done) }
        send()
    }

    private func take(_ event: ServerSentEvent, expired: Flag) -> Bool {
        let outcome = fold.apply(event)
        switch outcome {
        case .ignored: return true
        case .expired:
            expired.value = true
            return false
        case .ended(let status):
            self.status = status
            return false
        case .changed:
            phase = .following
            // Every connection starts over from nothing: not to be seen until it has caught up.
            if event.event == "partReset", !fold.covers(shown) { hold() }
            if holding != nil {
                // Not `event.id`, which stays set once any event had one.
                guard fold.covers(shown) || fold.lastEventNumber > heldAt else { return true }
                holding?.cancel(); holding = nil
            }
            publish()
            return true
        }
    }

    private func hold() {
        holding?.cancel()
        heldAt = fold.lastEventNumber
        let sleep = pacing.sleep
        holding = Task {
            do { try await sleep(Self.replayHold) } catch { return }
            self.release()
        }
    }

    private func release() {
        guard holding != nil, !Task.isCancelled else { return }
        holding = nil
        publish()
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
        if holding == nil { send() }
    }

    private func send() {
        waiting?.cancel(); waiting = nil
        // With the connection lost, a half-replayed reply is not shown over a longer one.
        if phase == .following || status != nil || fold.covers(shown) { shown = fold }
        // A state with no text yet does not make the first text wait.
        if shown.parts.contains(where: { !$0.text.isEmpty }) { lastSent = pacing.uptime() }
        continuation?.yield(ReplySnapshot(messageID: messageID, parts: shown.parts, updates: shown.updates,
                                          lastEventNumber: shown.lastEventNumber, phase: phase, drafts: shown.drafts))
    }

    private func finish(_ end: ReplySnapshot.Phase) {
        phase = end
        send()
    }
}
