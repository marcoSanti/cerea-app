import Foundation

/// Scheduled actions (`/schedules`, newer than 0.97.0): prompts sent to a chat or to a coding agent
/// on a timetable.
public enum ScheduleKind: String, Sendable { case chat, agent }
public enum RecurrenceKind: String, Sendable, CaseIterable { case hours, daily, weekdays, weekly, cron }
public enum ScheduleRunStatus: String, Sendable {
    case sent, failed
    case skippedStillRunning = "skipped-still-running"
    case skippedNoAccess = "skipped-no-access"
    case missedOffline = "missed-offline"
    case missedDowntime = "missed-downtime"
}
/// Where a chat schedule posts.
public enum ScheduleChatMode: String, Sendable { case `continue`, new, dedicated }
/// What a run may do with nobody there. `deny` is the agents' "Plan".
public enum SchedulePermission: String, Sendable { case deny, ask, allow }

public struct ScheduleRecurrence: Decodable, Hashable, Sendable {
    public struct Hours: Decodable, Hashable, Sendable { public var every: Int }
    public struct At: Decodable, Hashable, Sendable { public var at: String }
    public struct Weekly: Decodable, Hashable, Sendable { public var day: Int; public var at: String }
    public struct Cron: Decodable, Hashable, Sendable { public var expr: String }
    public var type: Open<RecurrenceKind>
    public var hours: Hours?
    public var daily: At?
    public var weekdays: At?
    public var weekly: Weekly?
    public var cron: Cron?

    public init(type: Open<RecurrenceKind>, hours: Hours? = nil, daily: At? = nil, weekdays: At? = nil,
                weekly: Weekly? = nil, cron: Cron? = nil) {
        self.type = type; self.hours = hours; self.daily = daily; self.weekdays = weekdays
        self.weekly = weekly; self.cron = cron
    }

    var json: JSONValue {
        var out: [String: JSONValue] = ["type": .string(type.raw)]
        if let hours { out["hours"] = .object(["every": .int(hours.every)]) }
        if let daily { out["daily"] = .object(["at": .string(daily.at)]) }
        if let weekdays { out["weekdays"] = .object(["at": .string(weekdays.at)]) }
        if let weekly { out["weekly"] = .object(["day": .int(weekly.day), "at": .string(weekly.at)]) }
        if let cron { out["cron"] = .object(["expr": .string(cron.expr)]) }
        return .object(out)
    }
}

public struct ScheduleTarget: Decodable, Hashable, Sendable {
    public struct Chat: Decodable, Hashable, Sendable {
        public var mode: String
        public var conversationId: String?
        public var dedicatedConversationId: String?
        public var model: String?
        public var projectId: String?
        public var permissionMode: String?
    }
    public struct Agent: Decodable, Hashable, Sendable {
        public struct Names: Decodable, Hashable, Sendable {
            public var computer: String?
            public var workspace: String?
            public var agent: String?
        }
        public var computerId: String
        public var workspaceId: String
        public var sessionMode: String
        public var agentId: String?
        public var modeId: String?
        public var modelId: String?
        public var permissionMode: String?
        public var names: Names?
    }
    public var kind: String
    /// Absent when the stored target can't be read.
    public var chat: Chat?
    public var agent: Agent?
}

public struct ScheduleCreator: Decodable, Hashable, Sendable {
    public struct Chat: Decodable, Hashable, Sendable {
        public var conversationId: String
        public var title: String?
    }
    public struct Agent: Decodable, Hashable, Sendable {
        public var computerId: String
        public var workspaceId: String
        public var agentId: String
        public var title: String?
    }
    public var kind: String
    public var chat: Chat?
    public var agent: Agent?
}

public struct Schedule: Decodable, Hashable, Sendable, Identifiable {
    /// One extra run that a run planned (from API revision 5 on).
    public struct Again: Decodable, Hashable, Sendable {
        public var at: String
        /// What the run that planned it left for it.
        public var note: String?
        public init(at: String, note: String? = nil) { self.at = at; self.note = note }
    }

    public var id: String
    public var name: String
    public var target: ScheduleTarget
    public var targetLabel: String?
    public var prompt: String
    public var recurrence: ScheduleRecurrence
    public var timezone: String
    public var enabled: Bool
    public var disabledReason: String?
    public var accessIssue: String?
    public var nextRunAt: String?
    @Soft public var again: Again?
    public var lastRunAt: String?
    public var lastStatus: Open<ScheduleRunStatus>?
    public var maxOccurrences: Int?
    public var firedCount: Int?
    @Soft public var createdBy: ScheduleCreator?

    public var kind: ScheduleKind { target.kind == ScheduleKind.agent.rawValue ? .agent : .chat }
    /// The chat this schedule posts into, when there is one.
    public var conversationID: String? { target.chat?.conversationId ?? target.chat?.dedicatedConversationId }

    /// Belongs to a chat: it posts into it.
    public func posts(into conversation: String) -> Bool {
        guard kind == .chat, let chat = target.chat else { return false }
        return chat.conversationId == conversation && chat.mode == ScheduleChatMode.continue.rawValue
            || chat.dedicatedConversationId == conversation
    }

    /// Should be looked at: its last run failed, it was switched off with a reason, or it is on
    /// but can't run.
    public var needsAttention: Bool {
        enabled ? lastStatus?.known == .failed || accessIssue?.isEmpty == false : disabledReason?.isEmpty == false
    }
}

public struct ScheduleList: Decodable, Sendable {
    @Lossy public var items: [Schedule]
    public var maxSchedules: Int?
}

/// One time a schedule was looked at, whether it ran or not.
public struct ScheduleOccurrence: Decodable, Hashable, Sendable, Identifiable {
    public struct Outcome: Decodable, Hashable, Sendable {
        public struct Chat: Decodable, Hashable, Sendable { public var conversationId: String }
        public struct Agent: Decodable, Hashable, Sendable {
            public var computerId: String
            public var workspaceId: String
            public var agentId: String
        }
        public var kind: String
        public var label: String?
        public var chat: Chat?
        public var agent: Agent?
    }
    public var id: String
    public var scheduleId: String
    public var scheduledFor: String?
    public var firedAt: String
    public var status: Open<ScheduleRunStatus>
    /// `schedule`, `manual` ("Run now") or `again`, an extra run that a run planned.
    public var trigger: String?
    public var detail: String?
    @Soft public var result: Outcome?
}

public struct SchedulePreview: Decodable, Hashable, Sendable {
    public var description: String?
    public var next: [String]
}

/// Whether scheduled chats can run while the user is away.
public struct ScheduleAccess: Decodable, Hashable, Sendable {
    public var required: Bool
    public var granted: Bool
    public var active: Bool
    public var chatSchedules: Int?
}

extension CereaClient {
    public func schedules() async throws -> ScheduleList { try await decode(Call(path: ["schedules"])) }

    public func schedule(_ id: String) async throws -> Schedule {
        try await decode(Call(path: ["schedules", "detail"], query: [("scheduleId", id)]))
    }

    public func createSchedule(_ body: [String: JSONValue]) async throws -> Schedule {
        try await decode(Call(method: "POST", path: ["schedules"], body: try Self.json(body)))
    }

    /// Only the fields given are changed; `target` and `recurrence` are replaced whole.
    public func changeSchedule(_ id: String, _ fields: [String: JSONValue]) async throws -> Schedule {
        var body = fields
        body["scheduleId"] = .string(id)
        return try await decode(Call(method: "PATCH", path: ["schedules"], body: try Self.json(body)))
    }

    public func deleteSchedule(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["schedules"], query: [("scheduleId", id)]))
    }

    /// The run it made, which may say it was skipped or failed.
    public func runSchedule(_ id: String) async throws -> ScheduleOccurrence {
        try await decode(Call(method: "POST", path: ["schedules", "run"],
                              body: try Self.json(["scheduleId": .string(id)]), timeout: 120))
    }

    public func scheduleRuns(_ id: String, cursor: String? = nil) async throws -> Page<ScheduleOccurrence> {
        try await page(["schedules", "runs"], cursor: cursor, limit: 50, query: [("scheduleId", id)])
    }

    public func previewSchedule(_ recurrence: ScheduleRecurrence, timezone: String) async throws -> SchedulePreview {
        try await decode(Call(method: "POST", path: ["schedules", "preview"],
                              body: try Self.json(["recurrence": recurrence.json, "timezone": .string(timezone)])))
    }

    public func scheduleAccess() async throws -> ScheduleAccess {
        try await decode(Call(path: ["schedules", "access"]))
    }

    /// A folder on a computer as a workspace; the computer decides what it allows.
    public func addWorkspace(computer: String, path: String, title: String) async throws -> WorkspaceRecord {
        var body: [String: JSONValue] = ["computerId": .string(computer), "path": .string(path)]
        if !title.isEmpty { body["title"] = .string(title) }
        return try await decode(Call(method: "POST", path: ["workspaces"], body: try Self.json(body),
                                     timeout: Self.computerWait))
    }
}
