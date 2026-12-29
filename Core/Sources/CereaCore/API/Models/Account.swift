import Foundation

public struct ChatModel: Decodable, Hashable, Sendable, Identifiable {
    public struct Abilities: Decodable, Hashable, Sendable {
        public var images: Bool?
        public var tools: Bool?
        public var reasoning: Bool?
        @Lossy public var reasoningEfforts: [String]
    }
    public var id: String
    public var name: String
    public var description: String?
    public var abilities: Abilities?
    public var contextLength: Int?
    public var isDefault: Bool?
    public var unlisted: Bool?
}

public struct CustomModel: Decodable, Hashable, Sendable, Identifiable {
    /// `custom:…`, as it is wherever a model is chosen.
    public var id: String
    public var name: String
    public var description: String?
    public var baseModelId: String
    public var systemPrompt: String?
    public var createdAt: String?
    public var updatedAt: String?
}

public struct Project: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var shared: Bool?
    public var role: String?
    // Revision 2 and newer.
    public var description: String?
    public var conversationCount: Int?
    public var knowledgeBaseIds: [String]?
    public var indexPastChats: Bool?
}

public struct Connector: Decodable, Hashable, Sendable, Identifiable {
    public struct Tool: Decodable, Hashable, Sendable {
        public var name: String
        public var description: String?
    }
    public var id: String
    public var name: String
    public var kind: String?
    public var enabled: Bool
    public var locked: Bool?
    public var status: String?
    @Lossy public var tools: [Tool]
    /// With `include=detail`, for a `computer` connector.
    public var computer: Place?

    public struct Place: Decodable, Hashable, Sendable {
        /// The computer's id.
        public var id: String
        /// The name in the computer's own configuration.
        public var server: String
        public var description: String?
        public var state: String?
        public var reason: String?
        public var name: String?
        public var position: Int?
        public var transport: String?
        public var allowedTools: [String]?
    }
}

/// One of the user's computers: what this app needs of it.
public struct Computer: Decodable, Sendable, Identifiable, Redacted {
    public var id: String
    public var name: String
    /// How an app finds its own computer. Never logged or shown.
    public var machineId: String
    public var online: Bool
}

public struct Settings: Decodable, Equatable, Sendable {
    public struct Notifications: Decodable, Equatable, Sendable {
        public init() {}
        public var permission: Bool?
        public var agentTurn: Bool?
        public var scheduleRun: Bool?
        public var backgroundTask: Bool?
        public var chatTurn: Bool?
    }
    public var defaultModelId: String?
    public var reasoningEfforts: [String: String]?
    public var imageOverrides: [String: Bool]?
    public var toolOverrides: [String: Bool]?
    public var reasoningOverrides: [String: Bool]?
    public var artifactOverrides: [String: Bool]?
    public var instructions: String?
    public var adminInstructions: String?
    public var language: String?
    @Lossy public var languages: [String]
    public var webSearchEnabled: Bool?
    public var toolApprovalPolicy: Open<ToolApproval>?
    public var memoryEnabled: Bool?
    public var relayedCoordinationEnabled: Bool?
    public var showRedactionValues: Bool?
    public var locationMode: String?
    public var locationPlace: String?
    public var notifications: Notifications?
    public var billingAccountId: String?
    public var documentReaderId: String?
}

/// The settings to change: only the fields set are sent, and nil clears one that can be cleared.
public struct SettingsPatch: Equatable, Sendable {
    public private(set) var fields: [String: JSONValue] = [:]
    public init() {}

    private static func optional(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }

    public mutating func setDefaultModel(_ id: String) { fields["defaultModelId"] = .string(id) }
    public mutating func setInstructions(_ text: String?) { fields["instructions"] = Self.optional(text) }
    public mutating func setLanguage(_ code: String?) { fields["language"] = Self.optional(code) }
    public mutating func setWebSearch(_ on: Bool) { fields["webSearchEnabled"] = .bool(on) }
    public mutating func setToolApproval(_ policy: ToolApproval) { fields["toolApprovalPolicy"] = .string(policy.rawValue) }
    public mutating func setMemory(_ on: Bool) { fields["memoryEnabled"] = .bool(on) }
    public mutating func setRelayedCoordination(_ on: Bool) { fields["relayedCoordinationEnabled"] = .bool(on) }
    public mutating func setShowRedactionValues(_ on: Bool) { fields["showRedactionValues"] = .bool(on) }
    public mutating func setLocation(mode: String, place: String? = nil) {
        fields["locationMode"] = .string(mode)
        fields["locationPlace"] = Self.optional(place)
    }
    public mutating func setBillingAccount(_ id: String?) { fields["billingAccountId"] = Self.optional(id) }
    public mutating func setDocumentReader(_ id: String?) { fields["documentReaderId"] = Self.optional(id) }
    public mutating func setNotification(_ name: String, _ on: Bool) {
        var all = fields["notifications"]?.object ?? [:]
        all[name] = .bool(on)
        fields["notifications"] = .object(all)
    }
    /// Per model; `effort` nil goes back to the model's own.
    public mutating func setReasoningEffort(_ effort: String?, model: String) {
        set("reasoningEfforts", model, Self.optional(effort))
    }
    public enum ModelOverride: String, Sendable {
        case images = "imageOverrides", tools = "toolOverrides", reasoning = "reasoningOverrides",
             artifacts = "artifactOverrides"
    }
    public mutating func setOverride(_ kind: ModelOverride, model: String, _ on: Bool?) {
        set(kind.rawValue, model, on.map(JSONValue.bool) ?? .null)
    }

    private mutating func set(_ field: String, _ model: String, _ value: JSONValue) {
        var all = fields[field]?.object ?? [:]
        all[model] = value
        fields[field] = .object(all)
    }
}

/// What an answer cost.
public struct MessageCost: Decodable, Hashable, Sendable {
    public var available: Bool
    public var cost: String?
    public var currency: String?
}

public struct BillingAccount: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isDefault: Bool?
    public var current: Bool?
}

public struct DocumentReader: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var isDefault: Bool?
}
