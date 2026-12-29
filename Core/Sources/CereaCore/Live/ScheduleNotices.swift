#if os(macOS) || os(Linux)
import Foundation

/// What is still to be told about scheduled runs and background work.
struct ScheduleNotices {
    /// Chats a run posted into, told about when their reply ends: the schedule's name.
    var chats: [String: String] = [:]
    /// The same for the sessions of agent schedules.
    var sessions: [AgentRef: String] = [:]
    /// Background tasks already told about.
    var tasks: Set<String> = []
    /// Replies that ended, numbered, for a run that is read after its reply is over.
    var ends = 0
    var ended: [String: (number: Int, state: ReplyStatus)] = [:]
}

extension Account {
    /// A schedule ran. What the run made is read, as the event names only the schedule.
    func ran(_ run: ScheduleRun) {
        guard let status = ScheduleRunStatus(rawValue: run.status),
              status != .skippedStillRunning, status != .missedDowntime else { return }
        let endsBefore = notices.ends
        Task { [weak self] in
            guard let self else { return }
            let client = self.client
            // A refusal here only means that there is nothing to say: no sign-in is asked for.
            guard let schedule = try? await client.schedule(run.scheduleId) else { return }
            let made = (try? await client.scheduleRuns(run.scheduleId))?.items.first?.result
            guard !closed else { return }
            let session = made?.agent.map { AgentRef(computer: $0.computerId, agent: $0.agentId) }
            let chat = made?.chat?.conversationId ?? schedule.conversationID ?? ""
            switch status {
            case .sent:
                if let session {
                    notices.sessions[session] = schedule.name
                } else if !chat.isEmpty {
                    if let end = notices.ended[chat], end.number > endsBefore {
                        tellReply(end.state, chat: chat, schedule: schedule.name)
                    } else {
                        notices.chats[chat] = schedule.name
                    }
                }
            case .failed, .missedOffline, .skippedNoAccess:
                let kind: LiveNotification.Kind = status == .failed ? .failed : status == .missedOffline ? .missed : .noAccess
                tell(kind, chat: chat, title: schedule.name, schedule: schedule.name, agent: session)
            case .skippedStillRunning, .missedDowntime:
                break
            }
        }
    }

    /// The end of a reply, kept for a run that is still being read, and the schedule it came from.
    func scheduleBehind(_ reply: FeedReply) -> String? {
        guard let state = reply.state.known else { return nil }
        notices.ends += 1
        notices.ended[reply.conversationId] = (notices.ends, state)
        return notices.chats.removeValue(forKey: reply.conversationId)
    }

    func tellReply(_ state: ReplyStatus, chat: String, schedule: String?) {
        guard state == .done || state == .failed else { return }
        tell(state == .done ? .reply : .failed, chat: chat, title: nil, schedule: schedule)
    }

    /// A background task that is over. One stopped by the user is not news.
    func taskChanged(_ task: FeedTask) {
        guard task.state.known == .done || task.state.known == .failed else {
            notices.tasks.remove(task.id)
            return
        }
        guard notices.tasks.insert(task.id).inserted else { return }
        tell(task.state.known == .done ? .reply : .failed, chat: task.conversationId, title: nil, task: task.id)
    }
}

extension ChatEngine {
    /// A session's news with the schedule that started its turn, if one did.
    public func marked(_ notification: LiveNotification) -> LiveNotification {
        guard let agent = notification.agent, notification.kind != .approval,
              let name = account?.notices.sessions.removeValue(forKey: agent) else { return notification }
        var out = notification
        out.schedule = name
        return out
    }
}
#endif
