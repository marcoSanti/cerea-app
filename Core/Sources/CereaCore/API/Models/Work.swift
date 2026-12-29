import Foundation

public enum ApprovalKind: String, Sendable { case tool, browser, question, form, link }
public enum ApprovalAction: String, Sendable { case accept, decline, cancel }

/// Something that waits for the user. Show every one of these fields that is there, and offer only
/// `actions`: an app must not show less than the web before the user allows something.
public struct Approval: Decodable, Hashable, Sendable, Identifiable {
    public struct Fact: Decodable, Hashable, Sendable { public var label: String; public var value: String }
    public struct Risk: Decodable, Hashable, Sendable, Identifiable { public var id: String; public var label: String }
    public struct Picture: Decodable, Hashable, Sendable { public var mime: String; public var base64: String }
    public struct Action: Decodable, Hashable, Sendable {
        public var label: String
        public var action: Open<ApprovalAction>
        public var content: [String: JSONValue]?
        public var help: String?
    }

    public var id: String
    public var conversationId: String
    public var conversationTitle: String?
    public var messageId: String?
    public var kind: Open<ApprovalKind>
    public var createdAt: String?
    public var expiresAt: String?
    public var title: String
    public var askedBy: String?
    public var server: String?
    public var message: String?
    // Not lossy: an item left out here would hide part of what the user allows.
    public var notes: [String]
    public var facts: [Fact]
    public var tool: String?
    public var argumentsText: String?
    public var risks: [Risk]
    public var url: String?
    public var picture: Picture?
    public var fields: [ApprovalField]
    public var actions: [Action]
}

public struct ApprovalField: Decodable, Hashable, Sendable {
    public enum Kind: String, Sendable { case string, number, boolean, select }
    public struct Option: Decodable, Hashable, Sendable {
        public var value: String
        public var label: String
        public var description: String?
    }
    public var name: String
    public var kind: Open<Kind>
    public var title: String?
    public var description: String?
    public var required: Bool
    public var minLength: Int?
    public var maxLength: Int?
    public var format: String?
    public var integer: Bool?
    public var minimum: Double?
    public var maximum: Double?
    public var multiple: Bool?
    public var options: [Option]?
    public var otherLabel: String?
    public var minItems: Int?
    public var maxItems: Int?
    public var `default`: JSONValue?
}

public struct ApprovalAnswered: Decodable, Hashable, Sendable {
    /// The reply that goes on, when one does.
    public var messageId: String?
}

public enum TaskState: String, Sendable {
    case running, needs_user, done, failed, cancelled, interrupted
    public var isActive: Bool { self == .running || self == .needs_user }
}

public struct BackgroundTask: Decodable, Hashable, Sendable, Identifiable {
    public struct Progress: Decodable, Hashable, Sendable {
        public var steps: Int
        public var activity: String?
    }
    public var id: String
    public var conversationId: String
    public var title: String
    public var state: Open<TaskState>
    public var runs: Int?
    public var progress: Progress?
    public var blocked: [String]?
    public var createdAt: String?
    public var updatedAt: String?
    public var finishedAt: String?
    /// The user archived it. Lists still return it.
    public var archived: Bool?
    /// The sub-agent it was before it moved to the background.
    public var movedFrom: String?
}

public struct SubAgent: Decodable, Hashable, Sendable, Identifiable {
    public var uuid: String
    public var messageId: String
    public var title: String
    public var model: String?
    public var kind: String?
    public var status: String
    public var truncated: Bool?
    public var createdAt: String?
    public var updatedAt: String?
    public var archived: Bool?
    public var id: String { uuid }
}

public struct TranscriptEntry: Decodable, Hashable, Sendable {
    public var kind: String
    public var text: String?
    public var failed: Bool?
    public var dropped: Bool?
    public var id: String?
    public var tool: String?
    public var builtin: Bool?
    public var label: String?
    public var args: String?
    public var outcome: String?
    public var result: String?
}

public struct TaskDetail: Decodable, Sendable {
    public var task: BackgroundTask
    public var result: String?
    public var error: String?
    public var transcript: Page<TranscriptEntry>
}

public struct SubAgentDetail: Decodable, Sendable {
    public var subAgent: SubAgent
    public var transcript: Page<TranscriptEntry>
    /// Nothing is newer than the `since` asked with.
    public var unchanged: Bool?
}

/// What the app's run of the reply's code gave (`codeExecution`, subtype `request`, no `runner`).
public struct CodeRunAnswer: Encodable, Equatable, Sendable {
    public struct Timeout: Encodable, Equatable, Sendable {
        public var seconds: Int
        public var mountedFiles: [String]
        public init(seconds: Int, mountedFiles: [String] = []) {
            self.seconds = seconds; self.mountedFiles = mountedFiles
        }
    }
    /// A file the run saved that is not uploaded.
    public struct NotSent: Encodable, Equatable, Sendable {
        public var name: String
        public var size: Int
        public init(name: String, size: Int) { self.name = name; self.size = size }
    }
    public var ok: Bool
    public var stdout: String
    public var stderr: String
    public var result: String?
    public var error: String?
    public var timeout: Timeout?
    /// Finished uploads made with the purpose `code_output`.
    public var uploads: [String]
    public var notSent: [NotSent]

    public init(ok: Bool, stdout: String = "", stderr: String = "", result: String? = nil, error: String? = nil,
                timeout: Timeout? = nil, uploads: [String] = [], notSent: [NotSent] = []) {
        self.ok = ok; self.stdout = stdout; self.stderr = stderr; self.result = result; self.error = error
        self.timeout = timeout; self.uploads = uploads; self.notSent = notSent
    }
}

public struct CodeRunAnswered: Decodable, Hashable, Sendable {
    /// The reply that goes on.
    public var messageId: String
}

/// What stopping and waking answer: an empty object.
public struct Acknowledged: Decodable, Hashable, Sendable {}
