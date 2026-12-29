import Foundation

extension CereaClient {
    // MARK: Account, models, settings

    public func me() async throws -> Me { try await session.me() }

    public func models(cursor: String? = nil, limit: Int? = nil) async throws -> Page<ChatModel> {
        try await page(["models"], cursor: cursor, limit: limit)
    }

    /// Nil when there is no such model. Ids hold slashes, so it is asked for in the query.
    public func model(id: String) async throws -> ChatModel? {
        let found: Page<ChatModel> = try await decode(Call(path: ["models"], query: [("id", id)]))
        return found.items.first
    }

    public func customModels(cursor: String? = nil, limit: Int? = nil) async throws -> Page<CustomModel> {
        try await page(["custom-models"], cursor: cursor, limit: limit)
    }

    public func settings() async throws -> Settings { try await decode(Call(path: ["settings"])) }

    public func changeSettings(_ patch: SettingsPatch) async throws -> Settings {
        try await decode(Call(method: "PATCH", path: ["settings"], body: try Self.json(patch.fields)))
    }

    /// Changes settings without asking for them back: 204, so the server need not read the models.
    public func setSettings(_ patch: SettingsPatch) async throws {
        try await perform(Call(method: "PATCH", path: ["settings"], body: try Self.json(patch.fields),
                               headers: ["Prefer": "return=minimal"]))
    }

    public func billingAccounts(cursor: String? = nil, limit: Int? = nil) async throws -> Page<BillingAccount> {
        try await page(["billing-accounts"], cursor: cursor, limit: limit)
    }

    public func documentReaders(cursor: String? = nil, limit: Int? = nil) async throws -> Page<DocumentReader> {
        try await page(["document-readers"], cursor: cursor, limit: limit)
    }

    public func projects(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Project> {
        try await page(["projects"], cursor: cursor, limit: limit)
    }

    public func connectors(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Connector> {
        try await page(["connectors"], cursor: cursor, limit: limit)
    }

    /// With what a settings screen needs, `Connector.computer` included.
    public func connectorDetails(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Connector> {
        try await page(["connectors"], cursor: cursor, limit: limit, query: [("include", "detail")])
    }

    /// Where to send the browser to sign in to a connector.
    public func signInConnector(_ id: String) async throws -> String {
        struct Answer: Decodable { var authorizeUrl: String }
        let answer: Answer = try await decode(Call(method: "POST", path: ["connectors", "sign-in"],
                                                   body: try Self.json(["id": .string(id)])))
        return answer.authorizeUrl
    }

    public func computers(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Computer> {
        try await page(["computers"], cursor: cursor, limit: limit)
    }

    public func remove(computer id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["computers"], query: [("id", id)]))
    }

    /// Turning on a computer's connector can throw `SignInError.reauthRequired`.
    public func setConnector(_ id: String, enabled: Bool) async throws -> Connector {
        try await decode(Call(method: "PATCH", path: ["connectors"],
                              body: try Self.json(["id": .string(id), "enabled": .bool(enabled)])))
    }

    // MARK: Conversations

    /// `content: false` searches titles only, for while the user is typing.
    public func conversations(cursor: String? = nil, limit: Int? = nil, search: String? = nil, content: Bool? = nil,
                              projectID: String? = nil, archived: Bool = false) async throws -> Page<ConversationSummary> {
        try await page(["conversations"], cursor: cursor, limit: limit, query: [
            ("q", search?.isEmpty == false ? search : nil), ("content", content.map { $0 ? "true" : "false" }),
            ("projectId", projectID), ("archived", archived ? "true" : nil),
        ])
    }

    /// Also marks it read.
    public func conversation(_ id: String) async throws -> Conversation {
        try await decode(Call(path: ["conversations", id]))
    }

    /// The same `idempotencyKey` again answers the first conversation, so keep it over a retry.
    public func createConversation(model: String, projectID: String? = nil, knowledgeBaseIDs: [String] = [],
                                   toolApproval: ToolApproval? = nil,
                                   idempotencyKey: String = UUID().uuidString) async throws -> Conversation {
        var body: [String: JSONValue] = ["model": .string(model), "idempotencyKey": .string(idempotencyKey)]
        if let projectID { body["projectId"] = .string(projectID) }
        if !knowledgeBaseIDs.isEmpty { body["knowledgeBaseIds"] = .array(knowledgeBaseIDs.map(JSONValue.string)) }
        if let toolApproval { body["toolApproval"] = .string(toolApproval.rawValue) }
        return try await decode(Call(method: "POST", path: ["conversations"], body: try Self.json(body)))
    }

    public func change(conversation id: String, _ patch: ConversationPatch) async throws -> Conversation {
        try await decode(Call(method: "PATCH", path: ["conversations", id], body: try Self.json(patch.fields)))
    }

    public func rename(conversation id: String, title: String) async throws -> Conversation {
        var patch = ConversationPatch()
        patch.setTitle(title)
        return try await change(conversation: id, patch)
    }

    /// Nil takes it out of its project.
    public func move(conversation id: String, toProject projectID: String?) async throws -> Conversation {
        var patch = ConversationPatch()
        patch.setProject(projectID)
        return try await change(conversation: id, patch)
    }

    /// Archiving also takes it out of its project.
    public func setArchived(conversation id: String, _ archived: Bool) async throws -> Conversation {
        var patch = ConversationPatch()
        patch.setArchived(archived)
        return try await change(conversation: id, patch)
    }

    /// `agents`: only with a server of `ownedSessionsRevision`, and only when the user was asked.
    public func deleteAllConversations(agents: AgentSessionsChoice? = nil) async throws {
        try await perform(Call(method: "DELETE", path: ["conversations"],
                               query: [("confirm", "delete-all"), ("agents", agents?.rawValue)], timeout: 300))
    }

    public func delete(conversation id: String, agents: AgentSessionsChoice? = nil) async throws {
        try await perform(Call(method: "DELETE", path: ["conversations", id], query: [("agents", agents?.rawValue)]))
    }

    /// Writes the title again. A title the user typed is kept (`conflict`).
    public func regenerateTitle(conversation id: String) async throws -> String {
        struct Answer: Decodable { var title: String }
        let answer: Answer = try await decode(Call(method: "POST", path: ["conversations", id, "title"]))
        return answer.title
    }

    // MARK: Messages

    /// Newest first: the whole tree, or the branch ending at `leaf`. Also marks it read.
    public func messages(conversation id: String, leaf: String? = nil, cursor: String? = nil,
                         limit: Int? = nil) async throws -> Page<Message> {
        try await page(["conversations", id, "messages"], cursor: cursor, limit: limit, query: [("leaf", leaf)])
    }

    /// One message as it is now.
    public func message(conversation id: String, id messageID: String) async throws -> Message {
        let found = try await messages(conversation: id, leaf: messageID, limit: 1)
        guard let message = found.items.first, message.id == messageID else { throw APIError.unreadable(status: 200) }
        return message
    }

    /// Deletes it and everything that follows it.
    public func delete(message: String, conversation id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["conversations", id, "messages", message]))
    }

    /// The updates whose long values the message and the stream cut, whole.
    public func toolUpdates(conversation id: String, message: String) async throws -> [ReplyUpdate] {
        struct Answer: Decodable { @Lossy var updates: [ReplyUpdate] }
        let answer: Answer = try await decode(Call(path: ["conversations", id, "messages", message, "tool-updates"]))
        return answer.updates
    }

    public func cost(conversation id: String, message: String) async throws -> MessageCost {
        try await decode(Call(path: ["conversations", id, "messages", message, "cost"]))
    }

    // MARK: Files

    public func files(conversation id: String, leaf: String? = nil, cursor: String? = nil,
                      limit: Int? = nil) async throws -> Page<ConversationFile> {
        try await page(["conversations", id, "files"], cursor: cursor, limit: limit, query: [("leafId", leaf)])
    }

    /// Ask with the same `leaf` the id was read with.
    public func file(conversation id: String, file: String, leaf: String? = nil) async throws -> ConversationFile {
        try await decode(Call(path: ["conversations", id, "files", file], query: [("leafId", leaf)]))
    }

    // MARK: Approvals

    public func approvals(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Approval> {
        try await page(["approvals"], cursor: cursor, limit: limit)
    }

    /// The same answer sent again is accepted, so a lost try can be repeated. `already_answered`
    /// and `no_longer_waiting` mean: drop the card.
    public func answer(approval: String, conversation id: String, action: String,
                       content: [String: JSONValue]? = nil) async throws -> ApprovalAnswered {
        var body: [String: JSONValue] = ["action": .string(action)]
        if let content { body["content"] = .object(content) }
        return try await decode(Call(method: "POST", path: ["conversations", id, "approvals", approval],
                                     body: try Self.json(body)))
    }

    // MARK: Tasks and sub-agents

    public func tasks(conversation id: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<BackgroundTask> {
        try await page(["conversations", id, "tasks"], cursor: cursor, limit: limit)
    }

    public func task(conversation id: String, task: String, cursor: String? = nil, limit: Int? = nil) async throws -> TaskDetail {
        try await decode(Call(path: ["conversations", id, "tasks", task],
                              query: [("cursor", cursor), ("limit", limit.map(String.init))]))
    }

    public func cancel(task: String, conversation id: String) async throws -> BackgroundTask {
        try await decode(Call(method: "POST", path: ["conversations", id, "tasks", task, "cancel"]))
    }

    /// `conflict` while it is working.
    public func setArchived(task: String, conversation id: String, _ archived: Bool) async throws -> BackgroundTask {
        try await decode(Call(method: "PATCH", path: ["conversations", id, "tasks", task],
                              body: try Self.json(["archived": .bool(archived)])))
    }

    /// With its transcript and result. `conflict` while it is working.
    public func delete(task: String, conversation id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["conversations", id, "tasks", task]))
    }

    public func subAgents(conversation id: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<SubAgent> {
        try await page(["conversations", id, "subagents"], cursor: cursor, limit: limit)
    }

    public func subAgent(conversation id: String, uuid: String, cursor: String? = nil,
                         limit: Int? = nil, since: String? = nil) async throws -> SubAgentDetail {
        try await decode(Call(path: ["conversations", id, "subagents", uuid],
                              query: [("cursor", cursor), ("limit", limit.map(String.init)), ("since", since)]))
    }

    /// `conflict` while it is working.
    public func setArchived(subAgent uuid: String, conversation id: String, _ archived: Bool) async throws {
        try await perform(Call(method: "PATCH", path: ["conversations", id, "subagents", uuid],
                               body: try Self.json(["archived": .bool(archived)])))
    }

    public func delete(subAgent uuid: String, conversation id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["conversations", id, "subagents", uuid]))
    }

    // MARK: Code runs

    /// Answers a run the reply asked this app for. The same answer again succeeds; another is
    /// `already_answered`, and after the reply stopped waiting `no_longer_waiting`.
    public func answer(codeRun executionID: String, conversation id: String,
                       _ answer: CodeRunAnswer) async throws -> CodeRunAnswered {
        try await decode(Call(method: "POST", path: ["conversations", id, "code-runs", executionID],
                              body: try JSONEncoder().encode(answer)))
    }

    /// Lets the reply go on without waiting for this sub-agent.
    public func sendToBackground(subAgent uuid: String, conversation id: String) async throws {
        try await perform(Call(method: "POST", path: ["conversations", id, "subagents", uuid, "background"]))
    }
}

/// The fields of a conversation to change; only those set are sent.
public struct ConversationPatch: Equatable, Sendable {
    public private(set) var fields: [String: JSONValue] = [:]
    public init() {}

    public mutating func setTitle(_ title: String) { fields["title"] = .string(title) }
    public mutating func setModel(_ id: String) { fields["model"] = .string(id) }
    public mutating func setProject(_ id: String?) { fields["projectId"] = id.map(JSONValue.string) ?? .null }
    public mutating func setArchived(_ archived: Bool) { fields["archived"] = .bool(archived) }
    public mutating func setKnowledgeBases(_ ids: [String]) { fields["knowledgeBaseIds"] = .array(ids.map(JSONValue.string)) }
    public mutating func setWebSearch(_ on: Bool) { fields["webSearch"] = .bool(on) }
    public mutating func setToolApproval(_ policy: ToolApproval) { fields["toolApproval"] = .string(policy.rawValue) }
    /// Nil goes back to the user's setting.
    public mutating func setReasoningEffort(_ effort: String?) {
        fields["reasoningEffort"] = effort.map(JSONValue.string) ?? .null
    }
}
