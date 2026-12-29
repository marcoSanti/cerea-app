import Foundation

// The payload of each kind of update, under the contract's names.

public struct StatusUpdate: Decodable, Hashable, Sendable {
    public var status: String
    public var message: String?
    @Whole public var statusCode: Int?
}

public struct TitleUpdate: Decodable, Hashable, Sendable {
    public var title: String
    public var source: String?
}

public struct ToolCall: Decodable, Hashable, Sendable {
    public var name: String
    public var parameters: [String: JSONValue]?
}

public struct ToolUpdate: Decodable, Hashable, Sendable {
    public struct Result: Decodable, Hashable, Sendable {
        public var status: String
        public var call: ToolCall?
        public var outputs: [JSONValue]?
        public var display: Bool?
        public var message: String?
        /// A page of the connector's to show.
        @Soft public var app: McpApp?
    }
    public var uuid: String
    public var call: ToolCall?
    /// Cerea's own tool, not one a connector offers.
    public var builtin: Bool?
    public var readOnlyNoAsk: Bool?
    public var parentUuid: String?
    public var result: Result?
    public var message: String?
    public var eta: Double?
    public var progress: Double?
    public var total: Double?
    public var truncated: Bool?
}

/// A file a run made.
public struct ProducedFile: Decodable, Hashable, Sendable {
    public var name: String
    public var fileId: String?
    public var versionId: String?
    @Whole public var size: Int?
    public var uploaded: Bool?
    public var prompt: String?
    public var revisedPrompt: String?
}

public struct FileUpdate: Decodable, Hashable, Sendable {
    public var name: String
    public var fileId: String?
    public var versionId: String?
    public var mime: String?
    public var withheld: Withheld?
}

public struct FinalAnswerUpdate: Decodable, Hashable, Sendable { public var interrupted: Bool }
public struct ReasoningStatusUpdate: Decodable, Hashable, Sendable { public var status: String }
public struct TurnStatsUpdate: Decodable, Hashable, Sendable { public var stats: TurnStats }

public struct ElicitationUpdate: Decodable, Hashable, Sendable {
    public struct Request: Decodable, Hashable, Sendable {
        public struct ToolApprovalAsk: Decodable, Hashable, Sendable {
            public var tool: String
            public var args: [String: JSONValue]?
        }
        public var elicitationId: String
        public var source: String?
        public var server: String?
        public var mode: String?
        public var message: String?
        public var fields: [JSONValue]?
        public var url: String?
        public var toolApproval: ToolApprovalAsk?
        public var childSessionId: String?
        public var childTitle: String?
        public var reviewNote: String?
        public var reviewing: Bool?
        public var permissionClass: String?
        public var readOnly: Bool?
        public var helper: JSONValue?
        public var browse: JSONValue?
        public var secretValue: JSONValue?
    }
    public var request: Request?
    public var expiresAt: Double?
    public var toolUuid: String?
    public var elicitationId: String?
    public var action: String?
    public var resolution: String?
    public var note: String?
    public var content: [String: JSONValue]?
    public var truncated: Bool?

    func hasExpired(at now: Date = Date()) -> Bool {
        expiresAt.map { $0 / 1000 <= now.timeIntervalSince1970 } ?? false
    }
}

public struct PlanUpdate: Decodable, Hashable, Sendable {
    public struct Step: Decodable, Hashable, Sendable {
        public var step: String
        public var status: String
        public var label: String?
        public var priority: String?
    }
    public var uuid: String
    public var goal: String
    @Lossy public var steps: [Step]
    public var explanation: String?
    public var version: Double?
}

public struct SubAgentUpdate: Decodable, Hashable, Sendable {
    public struct Step: Decodable, Hashable, Sendable {
        public var tool: String
        public var label: String
        public var outcome: String
    }
    public var uuid: String
    public var title: String
    public var model: String?
    public var preset: String?
    public var status: String
    public var activity: String?
    @Lossy public var steps: [Step]
    public var truncated: Bool?
}

public struct BrowseUpdate: Decodable, Hashable, Sendable {
    public struct Step: Decodable, Hashable, Sendable, Identifiable {
        /// The step's number (a `number` in the contract).
        public var id: Double
        public var action: String
        public var page: String?
        public var state: String
        public var note: String?
    }
    public struct Where: Decodable, Hashable, Sendable {
        public var kind: String
        public var name: String?
    }
    public var uuid: String
    public var goal: String
    public var model: String?
    public var vision: Bool?
    public var status: String
    public var `where`: Where?
    public var activity: String?
    public var waitingOn: String?
    public var driving: Bool?
    @Lossy public var steps: [Step]
    public var finalUrl: String?
    public var stoppedReason: String?
    public var stopDetail: String?
    public var stopNote: String?
    public var leftOpen: String?
    public var pageChanged: Bool?
    public var truncated: Bool?
}

public struct MemoryUpdate: Decodable, Hashable, Sendable {
    public var uuid: String
    public var action: String
    public var text: String
    public var documentId: String?
    public var memoryId: String?
    public var scope: String?
    public var projectId: String?
    public var knowledgeBaseId: String?
    public var knowledgeBaseName: String?
    public var source: String?
}

public struct TurnStateUpdate: Decodable, Hashable, Sendable {
    public struct Retry: Decodable, Hashable, Sendable {
        public var attempt: Double
        public var message: String
        public var next: Double?
    }
    public var state: String
    public var serverNow: Double?
    public var until: Double?
    public var reason: String?
    public var error: String?
    public var retry: Retry?
}

public struct BackgroundTaskUpdate: Decodable, Hashable, Sendable {
    public var taskId: String
    public var callId: String?
    public var state: String
    public var summary: String?
    public var text: String?
    public var followUp: Bool?
    public var automatic: Bool?
    public var truncated: Bool?
}

public struct CodeExecutionUpdate: Decodable, Hashable, Sendable {
    public struct Outcome: Decodable, Hashable, Sendable {
        public struct Timeout: Decodable, Hashable, Sendable {
            public var seconds: Double
            public var mountedFiles: [String]?
        }
        public var ok: Bool
        public var stdout: String
        public var stderr: String
        public var result: String?
        public var error: String?
        public var timeout: Timeout?
    }
    public var executionId: String?
    public var code: String?
    public var toolUuid: String?
    public var expiresAt: Double?
    public var runner: String?
    public var outcome: Outcome?
    @Lossy public var files: [ProducedFile]
    public var runKey: String?
    public var truncated: Bool?
}

public struct AgentSessionUpdate: Decodable, Hashable, Sendable {
    public struct Labels: Decodable, Hashable, Sendable {
        public var device: String
        public var workspace: String
    }
    public var action: String
    public var deviceId: String
    public var workspaceId: String
    public var sessionId: String
    public var title: String
    public var labels: Labels?
    public var wake: String?
}

/// Earlier messages being summarised for the model.
public struct CompactionUpdate: Decodable, Hashable, Sendable {
    public var status: String
    public var summary: String?
}

/// An artifact as far as it is written.
public struct ArtifactDraftUpdate: Decodable, Hashable, Sendable {
    public var toolCallId: String
    public var command: String?
    public var identifier: String?
    public var artifactType: String?
    public var title: String?
    public var content: String
    public var contentComplete: Bool?
    /// Only the start of a very long text is here.
    public var truncated: Bool?
}

public enum DraftKind: String, Sendable { case artifactDraft, toolDraft }

/// The `draft` event: the whole of one item so far. One replaces the one of the same type and id.
public struct ReplyDraft: Decodable, Hashable, Sendable {
    public var type: Open<DraftKind>
    public var id: String
    @Soft public var artifactDraft: ArtifactDraftUpdate?
    @Soft public var toolDraft: ToolDraftUpdate?
}

public struct ToolDraftUpdate: Decodable, Hashable, Sendable {
    public var toolCallId: String
    public var name: String
    @Whole public var bytes: Int?
}
