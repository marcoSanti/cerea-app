import Foundation

public struct FeedReply: Decodable, Hashable, Sendable {
    public var conversationId: String
    public var messageId: String
    public var state: Open<ReplyStatus>
}

public struct FeedApproval: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var conversationId: String
    /// `open` or `closed` on a change; a snapshot lists open ones without it.
    public var state: String?
}

public struct FeedTask: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var conversationId: String
    public var state: Open<TaskState>
}

public struct ScheduleRun: Decodable, Hashable, Sendable {
    public var scheduleId: String
    public var status: String
    public var at: String
}

public enum ConversationChange: String, Sendable { case created, renamed, archived, unarchived, deleted }

/// A top agent session that changed, or one of a snapshot that is not idle.
public struct FeedAgent: Decodable, Hashable, Sendable {
    public var computerId: String
    public var agentId: String
    public var state: Open<AgentState>
    public var ref: AgentRef { AgentRef(computer: computerId, agent: agentId) }
}

/// An ask of an agent session: its id is unique only within that session.
public struct FeedAgentAsk: Decodable, Hashable, Sendable {
    public var id: String
    public var computerId: String
    /// The session that asks, a sub-agent's included.
    public var agentId: String
    /// `open` or `closed` on a change.
    public var state: String?
}

public struct FeedSnapshot: Decodable, Hashable, Sendable {
    /// Only for a recent sign-in.
    @Soft public var agents: [FeedAgent]?
    @Soft public var agentApprovals: [FeedAgentAsk]?
    @Lossy public var replies: [FeedReply]
    @Lossy public var approvals: [FeedApproval]
    @Lossy public var tasks: [FeedTask]
}
