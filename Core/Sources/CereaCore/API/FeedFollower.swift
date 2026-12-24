import Foundation

/// What is open for the user now: ids and states. Details come from the other endpoints.
public struct FeedState: Sendable, Equatable {
    public var replies: [FeedReply] = []
    public var approvals: [FeedApproval] = []
    public var tasks: [FeedTask] = []
    /// False until the first snapshot, and while the connection is lost.
    public var connected = false
}

public enum FeedEvent: Sendable, Equatable {
    /// What was held is replaced. There is no history: read the conversation list again, and
    /// whatever else is shown.
    case snapshot
    case reply(FeedReply)
    case approval(FeedApproval, open: Bool)
    case task(FeedTask)
    case scheduleRun(ScheduleRun)
    case conversation(id: String, change: Open<ConversationChange>)
    case disconnected
    /// It stopped for good.
    case failed(FollowFailure)
}

public struct FeedUpdate: Sendable, Equatable {
    public var event: FeedEvent
    public var state: FeedState
}

/// Follows `GET /api/v3/events`. The server closes it every 10 minutes and it is opened again.
public actor FeedFollower {
    private let client: CereaClient
    private let pacing: Pacing
    private var state = FeedState()
    private var continuation: AsyncStream<FeedUpdate>.Continuation?
    private var heardSnapshot = false
    /// The connection's, for the tests.
    private(set) var transport: StreamTransport?

    public init(client: CereaClient, pacing: Pacing = .real) {
        self.client = client
        self.pacing = pacing
    }

    /// Every change, none dropped. Call it once; cancelling the reading task stops it.
    public nonisolated func updates() -> AsyncStream<FeedUpdate> {
        AsyncStream(FeedUpdate.self) { continuation in
            let task = Task { await self.run(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func emit(_ event: FeedEvent) { continuation?.yield(FeedUpdate(event: event, state: state)) }

    private func run(_ out: AsyncStream<FeedUpdate>.Continuation) async {
        guard continuation == nil else { return out.finish() }
        continuation = out
        let transport = StreamTransport(trust: client.session.trust)
        self.transport = transport
        defer { transport.invalidate(); out.finish() }
        let connection = EventConnection(client: client, transport: transport, pacing: pacing)
        var failures = 0
        while !Task.isCancelled {
            heardSnapshot = false
            let started = pacing.uptime()
            let end = await connection.run(CereaClient.Call(path: ["events"]), lastEventID: nil) { event in
                await self.take(event)
            }
            if Task.isCancelled { return }
            // Only a connection that lasted starts the backoff over.
            if pacing.uptime() - started >= 30 { failures = 0 }
            var wait: TimeInterval?
            var lost = true
            switch end {
            case .refused(let error):
                state.connected = false
                return emit(.failed(FollowFailure(error)))
            case .unreachable(let asked, _): wait = asked
            case .silent, .broken: break
            // The planned end after a snapshot is not worth showing.
            case .closed, .done: lost = !heardSnapshot
            }
            if lost, state.connected {
                state.connected = false
                emit(.disconnected)
            }
            do { try await pacing.sleep(pacing.delay(asked: wait, attempt: failures)) } catch { return }
            failures += 1
        }
    }

    private struct Change: Decodable { var conversationId: String; var change: Open<ConversationChange> }

    private func take(_ event: ServerSentEvent) -> Bool {
        let data = Data(event.data.utf8)
        func read<T: Decodable>(_ type: T.Type) -> T? { try? decodeJSON(T.self, from: data) }
        switch event.event {
        case "snapshot":
            guard let found = read(FeedSnapshot.self) else { return true }
            heardSnapshot = true
            state = FeedState(replies: found.replies, approvals: found.approvals, tasks: found.tasks, connected: true)
            emit(.snapshot)
        case "reply":
            guard let reply = read(FeedReply.self), let known = reply.state.known else { return true }
            state.replies.removeAll { $0.conversationId == reply.conversationId && $0.messageId == reply.messageId }
            if known.isUnfinished { state.replies.append(reply) }
            emit(.reply(reply))
        case "approval":
            guard var approval = read(FeedApproval.self), let now = approval.state,
                  now == "open" || now == "closed" else { return true }
            approval.state = nil
            state.approvals.removeAll { $0.id == approval.id }
            if now == "open" { state.approvals.append(approval) }
            emit(.approval(approval, open: now == "open"))
        case "task":
            guard let task = read(FeedTask.self), let known = task.state.known else { return true }
            state.tasks.removeAll { $0.id == task.id }
            if known.isActive { state.tasks.append(task) }
            emit(.task(task))
        case "schedule_run":
            if let run = read(ScheduleRun.self) { emit(.scheduleRun(run)) }
        case "conversation":
            if let change = read(Change.self), change.change.known != nil {
                emit(.conversation(id: change.conversationId, change: change.change))
            }
        default: break
        }
        return true
    }
}
