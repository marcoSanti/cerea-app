import Foundation

public enum ReplyStatus: String, Sendable {
    case running, waiting, awaiting_input, done, stopped, failed
    /// More of the reply may come.
    public var isUnfinished: Bool { self == .running || self == .waiting || self == .awaiting_input }
}

public enum ToolApproval: String, Sendable { case alwaysAllow = "always-allow", manual }
public enum MessageRole: String, Sendable { case user, assistant, system }

/// The last reply of a conversation, as the conversation says it.
public struct ConversationReply: Decodable, Hashable, Sendable {
    public var messageId: String
    public var status: Open<ReplyStatus>
    public var until: String?
    public var reason: String?
    public var error: String?
}

public struct ConversationSummary: Decodable, Hashable, Sendable, Identifiable {
    public struct Snippet: Decodable, Hashable, Sendable {
        /// UTF-16 offsets into `text`, `end` excluded.
        public struct Span: Decodable, Hashable, Sendable { public var start: Int; public var end: Int }
        public var text: String
        @Lossy public var spans: [Span]
        public var from: Open<MessageRole>
        public var messageId: String
    }

    public var id: String
    public var title: String
    public var titleByUser: Bool?
    public var model: String?
    public var projectId: String?
    public var unread: Bool?
    public var archivedAt: String?
    public var updatedAt: String?
    public var lastActivityAt: String?
    public var snippet: Snippet?

    public var lastActivity: Date? { parseDate(lastActivityAt) ?? parseDate(updatedAt) }
}

public struct Conversation: Decodable, Hashable, Sendable, Identifiable {
    public struct KnowledgeBase: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
    }

    public var id: String
    public var title: String
    public var titleByUser: Bool?
    public var model: String
    public var projectId: String?
    public var projectName: String?
    /// The instructions the chat was started with; nil when it has none.
    public var systemPrompt: String?
    @Lossy public var knowledgeBases: [KnowledgeBase]
    /// Nil: the user's setting applies (also for the next two).
    public var webSearch: Bool?
    public var toolApproval: Open<ToolApproval>?
    public var reasoningEffort: String?
    public var unread: Bool?
    public var archivedAt: String?
    /// Only answering a change that archived it: it was taken out of its project.
    public var leftProject: Bool?
    public var createdAt: String?
    public var updatedAt: String?
    public var lastActivityAt: String?
    @Soft public var reply: ConversationReply?

    public var lastActivity: Date? { parseDate(lastActivityAt) ?? parseDate(updatedAt) }
}
