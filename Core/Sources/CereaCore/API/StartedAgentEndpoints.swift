import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What becomes of the agent sessions that deleted chats started. Left out, the server keeps them.
public enum AgentSessionsChoice: String, Equatable, Sendable { case delete, keep }

/// What is about to be deleted.
public enum StartedScope: Equatable, Sendable {
    case chats([String]), projects([String]), all

    /// The most chats, or projects, one request asks about.
    static let most = 100

    var parts: [StartedScope] {
        func cut(_ ids: [String], _ part: ([String]) -> StartedScope) -> [StartedScope] {
            stride(from: 0, to: ids.count, by: Self.most).map { part(Array(ids[$0..<min($0 + Self.most, ids.count)])) }
        }
        return switch self {
        case .chats(let ids): cut(ids) { .chats($0) }
        case .projects(let ids): cut(ids) { .projects($0) }
        case .all: [.all]
        }
    }

    fileprivate var query: (String, String?) {
        switch self {
        case .chats(let ids): ("conversationIds", ids.joined(separator: ","))
        case .projects(let ids): ("projectIds", ids.joined(separator: ","))
        case .all: ("all", "true")
        }
    }
}

/// A session that a chat being deleted started.
public struct StartedAgent: Decodable, Equatable, Sendable, Identifiable {
    public var computerId: String
    public var computer: String?
    public var agentId: String
    public var title: String?
    public var workspace: String?
    public var conversationId: String?
    public var projectId: String?
    public var state: Open<AgentState>?
    /// Deleted when its computer is back.
    public var computerOffline: Bool?
    public var usedByAnotherConversation: Bool?
    public var id: String { computerId + "\n" + agentId }
}

extension CereaClient {
    /// The revision of the contract from which chats own the sessions they started.
    public static let ownedSessionsRevision = 6

    /// One request: a part of a scope. An entry that can't be read fails the whole answer, as a
    /// session that is not shown must not be deleted.
    func startedAgents(_ part: StartedScope) async throws -> [StartedAgent] {
        struct Answer: Decodable { var items: [StartedAgent] }
        let answer: Answer = try await decode(Call(path: ["agents", "started"], query: [part.query]))
        return answer.items
    }

    /// Keeps a session as its own: no chat owns it from then on.
    public func detachAgent(_ ref: AgentRef) async throws {
        try await perform(Call(method: "DELETE", path: ["agents", "conversations"],
                               query: [("computerId", ref.computer), ("agentId", ref.agent)], timeout: Self.computerWait))
    }
}
