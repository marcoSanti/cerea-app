import Foundation

/// The form of a schedule, as typed. What the server checks it checks again.
public struct ScheduleDraft: Equatable, Sendable {
    public static let longestName = 80, longestPrompt = 8000
    public static let newWorkspace = "__new__"

    public enum Problem: Equatable, Sendable {
        case name, grant, chat, model, computer, workspace, folder, prompt, stopAfter
    }

    public var name = ""
    public var prompt = ""
    public var kind = ScheduleKind.chat

    public var repeats = RecurrenceKind.daily
    public var everyHours = "4"
    public var at = "09:00"
    /// Sunday is 0.
    public var weekday = 1
    public var cron = "0 9 * * 1-5"
    public var timezone = TimeZone.current.identifier
    public var enabled = true
    public var stopAfter = ""

    // A chat.
    public var chatMode = ScheduleChatMode.continue
    public var conversationID = ""
    public var chatTitle = ""
    public var model = ""
    public var chatPermission = SchedulePermission.ask
    /// The chat "Schedule…" was asked from: new chats take its model and project.
    public var templateChatID: String?
    var projectID: String?

    // An agent.
    public var computer = ""
    /// A workspace's id, `newWorkspace`, or empty.
    public var workspace = ""
    public var newPath = ""
    public var newTitle = ""
    /// Empty: a new session each run.
    public var session = ""
    public var mode = ""
    public var agentModel = ""
    public var permission = SchedulePermission.ask
    /// Names kept with the schedule, shown while the computer can't be asked.
    public var workspaceName = ""
    public var sessionName = ""

    public init(kind: ScheduleKind = .chat) { self.kind = kind }

    /// "Schedule…" on a chat.
    public init(chat id: String, title: String) {
        kind = .chat
        conversationID = id
        chatTitle = title
        templateChatID = id
        name = String(title.prefix(Self.longestName))
    }

    /// An existing schedule, to change it.
    public init(_ schedule: Schedule) {
        kind = schedule.kind
        name = schedule.name
        prompt = schedule.prompt
        enabled = schedule.enabled
        timezone = schedule.timezone
        stopAfter = schedule.maxOccurrences.map(String.init) ?? ""
        let r = schedule.recurrence
        repeats = r.type.known ?? .daily
        if let hours = r.hours { everyHours = String(hours.every) }
        if let time = r.daily?.at ?? r.weekdays?.at ?? r.weekly?.at { at = time }
        if let weekly = r.weekly { weekday = weekly.day }
        if let expression = r.cron?.expr { cron = expression }
        if let chat = schedule.target.chat {
            chatMode = ScheduleChatMode(rawValue: chat.mode) ?? .continue
            conversationID = chat.conversationId ?? ""
            model = chat.model ?? ""
            projectID = chat.projectId
            chatPermission = chat.permissionMode == "allow" ? .allow : .ask
            chatTitle = schedule.targetLabel.map(Self.chatName) ?? ""
        }
        if let agent = schedule.target.agent {
            computer = agent.computerId
            workspace = agent.workspaceId
            session = agent.sessionMode == "existing" ? agent.agentId ?? "" : ""
            mode = agent.modeId ?? ""
            agentModel = agent.modelId ?? ""
            permission = agent.permissionMode.flatMap(SchedulePermission.init) ?? .ask
            workspaceName = agent.names?.workspace ?? ""
            sessionName = agent.names?.agent ?? ""
        }
    }

    /// "Chat › Title" is said as "Title".
    static func chatName(_ label: String) -> String {
        guard let at = label.range(of: "›") else { return label }
        return label[at.upperBound...].trimmingCharacters(in: .whitespaces)
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var recurrence: ScheduleRecurrence {
        let type = Open(repeats)
        switch repeats {
        case .hours: return ScheduleRecurrence(type: type, hours: .init(every: Int(clean(everyHours)) ?? 0))
        case .daily: return ScheduleRecurrence(type: type, daily: .init(at: at))
        case .weekdays: return ScheduleRecurrence(type: type, weekdays: .init(at: at))
        case .weekly: return ScheduleRecurrence(type: type, weekly: .init(day: weekday, at: at))
        case .cron: return ScheduleRecurrence(type: type, cron: .init(expr: clean(cron)))
        }
    }

    /// Nil: no end. Zero and words are refused by `problem`.
    public var stopAfterRuns: Int? { Int(clean(stopAfter)) }

    public var makesWorkspace: Bool { workspace == Self.newWorkspace }

    /// What is missing, the first first. `grantMissing`: this server needs background access and
    /// the user's sign-in did not give it.
    public func problem(grantMissing: Bool) -> Problem? {
        if clean(name).isEmpty { return .name }
        if kind == .chat {
            if enabled && grantMissing { return .grant }
            if chatMode == .continue && conversationID.isEmpty { return .chat }
            if chatMode != .continue && model.isEmpty && templateChatID == nil { return .model }
        } else {
            if computer.isEmpty { return .computer }
            if workspace.isEmpty { return .workspace }
            if makesWorkspace && clean(newPath).isEmpty { return .folder }
        }
        if clean(prompt).isEmpty { return .prompt }
        let cap = clean(stopAfter)
        if !cap.isEmpty, !(Int(cap).map { (1...100_000).contains($0) } ?? false) { return .stopAfter }
        return nil
    }

    private func target() -> JSONValue {
        if kind == .chat {
            var chat: [String: JSONValue] = ["mode": .string(chatMode.rawValue),
                                             "permissionMode": .string(chatPermission.rawValue)]
            if chatMode == .continue {
                chat["conversationId"] = .string(conversationID)
            } else {
                if let templateChatID { chat["conversationId"] = .string(templateChatID) }
                if !model.isEmpty { chat["model"] = .string(model) }
                if let projectID, templateChatID == nil { chat["projectId"] = .string(projectID) }
            }
            return .object(["kind": .string("chat"), "chat": .object(chat)])
        }
        let existing = !session.isEmpty && !makesWorkspace
        var agent: [String: JSONValue] = [
            "computerId": .string(computer), "workspaceId": .string(workspace),
            "sessionMode": .string(existing ? "existing" : "new"), "permissionMode": .string(permission.rawValue),
        ]
        if existing { agent["agentId"] = .string(session) }
        if !mode.isEmpty { agent["modeId"] = .string(mode) }
        if !agentModel.isEmpty { agent["modelId"] = .string(agentModel) }
        var names: [String: JSONValue] = [:]
        if !workspaceName.isEmpty { names["workspace"] = .string(workspaceName) }
        if existing && !sessionName.isEmpty { names["agent"] = .string(sessionName) }
        if !names.isEmpty { agent["names"] = .object(names) }
        return .object(["kind": .string("agent"), "agent": .object(agent)])
    }

    /// The whole form, for making a schedule and for changing one.
    public var body: [String: JSONValue] {
        ["name": .string(clean(name)), "prompt": .string(clean(prompt)), "recurrence": recurrence.json,
         "timezone": .string(timezone), "enabled": .bool(enabled),
         "maxOccurrences": stopAfterRuns.map { JSONValue.int($0) } ?? .null, "target": target()]
    }
}
