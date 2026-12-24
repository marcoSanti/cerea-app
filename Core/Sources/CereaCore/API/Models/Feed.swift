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

public struct FeedSnapshot: Decodable, Hashable, Sendable {
    @Lossy public var replies: [FeedReply]
    @Lossy public var approvals: [FeedApproval]
    @Lossy public var tasks: [FeedTask]
}
