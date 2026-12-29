import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The calls of the agent screens. All need a sign-in from the last 7 days
/// (`SignInError.reauthRequired`). Those that change something on a computer can answer
/// `computer_did_not_answer`: it may have been done.
extension CereaClient {
    /// A computer is asked, which can take a while.
    static let computerWait: TimeInterval = 90

    public func agentMachines(cursor: String? = nil) async throws -> Page<AgentMachine> {
        try await page(["computers"], cursor: cursor, limit: 100, query: [("include", "agents")])
    }

    public func workspaces(computer: String, cursor: String? = nil) async throws -> Page<WorkspaceRecord> {
        try await decode(Call(path: ["workspaces"], query: [("computerId", computer), ("cursor", cursor), ("limit", "200")],
                              timeout: Self.computerWait))
    }

    public func agents(computer: String, workspace: String? = nil, cursor: String? = nil) async throws -> AgentListPage {
        try await decode(Call(path: ["agents"], query: [("computerId", computer), ("workspaceId", workspace),
                                                        ("cursor", cursor), ("limit", "500")],
                              timeout: Self.computerWait))
    }

    private static func of(_ ref: AgentRef) -> [(String, String?)] {
        [("computerId", ref.computer), ("agentId", ref.agent)]
    }

    public func agentDetail(_ ref: AgentRef) async throws -> AgentDetail {
        try await decode(Call(path: ["agents", "detail"], query: Self.of(ref), timeout: Self.computerWait))
    }

    public func startAgent(computer: String, workspace: String, engine: String, mode: String?, model: String?,
                           title: String?) async throws -> AgentRecord {
        var body: [String: JSONValue] = ["computerId": .string(computer), "workspaceId": .string(workspace),
                                         "engineId": .string(engine)]
        if let mode { body["modeId"] = .string(mode) }
        if let model { body["modelId"] = .string(model) }
        if let title { body["title"] = .string(title) }
        struct Answer: Decodable { var agent: AgentRecord }
        let answer: Answer = try await decode(Call(method: "POST", path: ["agents"], body: try Self.json(body),
                                                   timeout: Self.computerWait))
        return answer.agent
    }

    /// `field` is one of `name`, `mode`, `model`, `effort` and `permissions`.
    public func updateAgent(_ ref: AgentRef, field: String, value: JSONValue) async throws {
        try await perform(Call(method: "PATCH", path: ["agents"], body: try Self.json([
            "computerId": .string(ref.computer), "agentId": .string(ref.agent), field: value,
        ]), timeout: Self.computerWait))
    }

    public func deleteAgent(_ ref: AgentRef) async throws {
        try await perform(Call(method: "DELETE", path: ["agents"], query: Self.of(ref), timeout: Self.computerWait))
    }

    public func agentMessages(_ ref: AgentRef, before: String? = nil, limit: Int? = nil) async throws -> AgentMessagePage {
        try await decode(Call(path: ["agents", "messages"],
                              query: Self.of(ref) + [("before", before), ("limit", limit.map(String.init))],
                              timeout: Self.computerWait))
    }

    /// Give `text` or `command`. `pasted` is left out: this app does not watch its input.
    public func sendToAgent(_ ref: AgentRef, text: String?, command: (name: String, arguments: String, templateHash: String?)? = nil,
                            messageID: String, uploads: [String] = []) async throws {
        var body: [String: JSONValue] = ["computerId": .string(ref.computer), "agentId": .string(ref.agent),
                                         "messageId": .string(messageID)]
        if let command {
            var run: [String: JSONValue] = ["name": .string(command.name), "arguments": .string(command.arguments)]
            if let hash = command.templateHash { run["templateHash"] = .string(hash) }
            body["command"] = .object(run)
        } else if let text, !text.isEmpty {
            body["text"] = .string(text)
        }
        if !uploads.isEmpty { body["uploads"] = .array(uploads.map(JSONValue.string)) }
        try await perform(Call(method: "POST", path: ["agents", "messages"], body: try Self.json(body),
                               timeout: Self.computerWait))
    }

    public func withdrawFromAgent(_ ref: AgentRef, messageID: String) async throws {
        try await perform(Call(method: "DELETE", path: ["agents", "messages"],
                               query: Self.of(ref) + [("messageId", messageID)], timeout: Self.computerWait))
    }

    public func stopAgent(_ ref: AgentRef) async throws {
        try await perform(Call(method: "POST", path: ["agents", "stop"], body: try Self.json([
            "computerId": .string(ref.computer), "agentId": .string(ref.agent),
        ]), timeout: Self.computerWait))
    }

    /// `all`: also the entries of archived chats and the sessions kept as their own, which a server
    /// of `ownedSessionsRevision` marks.
    public func agentChatLinks(cursor: String? = nil, all: Bool = false) async throws -> Page<AgentChatLink> {
        try await page(["agents", "conversations"], cursor: cursor, limit: 500,
                       query: [("includeArchived", all ? "true" : nil), ("includeDetached", all ? "true" : nil)])
    }

    public func agentCommands(_ ref: AgentRef) async throws -> [AgentCommandRecord] {
        struct Answer: Decodable { @Lossy var items: [AgentCommandRecord] }
        let answer: Answer = try await decode(Call(path: ["agents", "commands"], query: Self.of(ref),
                                                   timeout: Self.computerWait))
        return answer.items
    }

    public func agentEngines(computer: String) async throws -> [AgentEngine] {
        struct Answer: Decodable { @Lossy var items: [AgentEngine] }
        let answer: Answer = try await decode(Call(path: ["agents", "engines"], query: [("computerId", computer)]))
        return answer.items
    }

    private static func engineQuery(_ computer: String, _ engine: String, _ workspace: String?) -> [(String, String?)] {
        [("computerId", computer), ("engineId", engine), ("workspaceId", workspace)]
    }

    public func agentModels(computer: String, engine: String, workspace: String?) async throws -> [AgentEngineModel] {
        struct Answer: Decodable { @Lossy var items: [AgentEngineModel] }
        let answer: Answer = try await decode(Call(path: ["agents", "engines", "models"],
                                                   query: Self.engineQuery(computer, engine, workspace),
                                                   timeout: Self.computerWait))
        return answer.items
    }

    public func agentModes(computer: String, engine: String, workspace: String?) async throws -> [AgentEngineMode] {
        struct Answer: Decodable { @Lossy var items: [AgentEngineMode] }
        let answer: Answer = try await decode(Call(path: ["agents", "engines", "modes"],
                                                   query: Self.engineQuery(computer, engine, workspace),
                                                   timeout: Self.computerWait))
        return answer.items
    }

    public func agentAsks(computer: String, cursor: String? = nil) async throws -> AgentAskPage {
        try await decode(Call(path: ["agents", "approvals"], query: [("computerId", computer), ("cursor", cursor), ("limit", "100")],
                              timeout: Self.computerWait))
    }

    /// Send a listed action's `action` and `content` as they are, with a question's answers added.
    public func answerAgentAsk(_ ref: AgentRef, ask: String, action: String, content: [String: JSONValue]?) async throws {
        var body: [String: JSONValue] = ["computerId": .string(ref.computer), "agentId": .string(ref.agent),
                                         "id": .string(ask), "action": .string(action)]
        if let content { body["content"] = .object(content) }
        try await perform(Call(method: "POST", path: ["agents", "approvals"], body: try Self.json(body),
                               timeout: Self.computerWait))
    }

    /// `scope`: `session` or `uncommitted`.
    public func agentChanges(_ ref: AgentRef, scope: String) async throws -> AgentChangesRecord {
        try await decode(Call(path: ["agents", "changes"], query: Self.of(ref) + [("scope", scope)],
                              timeout: Self.computerWait))
    }

    public func agentSubagents(_ ref: AgentRef) async throws -> [AgentSubagentRecord] {
        struct Answer: Decodable { @Lossy var items: [AgentSubagentRecord] }
        let answer: Answer = try await decode(Call(path: ["agents", "subagents"], query: Self.of(ref),
                                                   timeout: Self.computerWait))
        return answer.items
    }
}
