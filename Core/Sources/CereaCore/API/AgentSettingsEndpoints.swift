import Foundation

/// Who answers each kind of request of a session on Auto.
public enum AgentPermissionKinds {
    public static let all = ["edit", "command", "web", "outside", "secrets", "agents", "tools", "loop"]
    public static let defaults = ["edit": "run", "command": "reviewer", "web": "run", "outside": "rules",
                                  "secrets": "you", "agents": "run", "tools": "run", "loop": "you"]
    /// What may be chosen for a kind. A repeated action always comes to the user.
    public static func offered(_ kind: String) -> [String] {
        switch kind {
        case "loop": ["you"]
        case "secrets": ["reviewer", "you"]
        case "outside": ["run", "rules", "reviewer", "you"]
        default: ["run", "reviewer", "you"]
        }
    }
}

public struct AutoApproval: Decodable, Hashable, Sendable {
    public struct Stored: Decodable, Hashable, Sendable {
        public var enabled: Bool
        public var decisionModelId: String?
        public var threshold: Double
        public var instructions: String?
        public var perClass: [String: String]?
        public var sessionStartStep: String?
        public var sessionStartModel: String?
    }
    public struct SessionModel: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
    }
    public struct Frame: Decodable, Hashable, Sendable {
        public struct Example: Decodable, Hashable, Sendable {
            public var command: String
            public var input: String
        }
        public var defaultInstructions: String
        public var top: String?
        public var bottom: String?
        public var exampleWithContext: Example?
    }
    public var settings: Stored
    @Lossy public var sessionModels: [SessionModel]
    public var frame: Frame
    public var deploymentEnabled: Bool?
    public var killSwitchOn: Bool?
    @Lossy public var decisionModels: [String]
    /// `ok`, `unreachable` or `no_gateway`.
    public var catalogue: String?
}

/// The auto-approval form. Only what was changed is sent, so that changes made elsewhere stay.
public struct AutoApprovalDraft: Equatable, Sendable {
    public static let lowest = 0.5, highest = 0.99, longest = 4000
    /// What the fixed text around the policy is marked with; the server refuses them.
    public static let markers = ["<<<", ">>>", "```", "</", "[[", "]]", "BEGIN ", "END "]

    public var enabled = false
    public var modelID = ""
    public var threshold = 0.85
    /// The default policy's text while the user has none of their own.
    public var instructions = ""
    public var defaultInstructions = ""
    public var perClass = AgentPermissionKinds.defaults
    public var startStep = "ask"
    /// Empty: the computer's default.
    public var startModel = ""

    public init() {}

    public init(_ from: AutoApproval) {
        let s = from.settings
        enabled = s.enabled
        modelID = s.decisionModelId ?? ""
        threshold = s.threshold
        defaultInstructions = from.frame.defaultInstructions
        let own = s.instructions ?? ""
        instructions = own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultInstructions : own
        perClass = AgentPermissionKinds.defaults.merging(s.perClass ?? [:]) { _, new in new }
        perClass["loop"] = "you"
        startStep = s.sessionStartStep ?? "ask"
        startModel = s.sessionStartModel ?? ""
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var usesDefault: Bool {
        trimmed(instructions).isEmpty || trimmed(instructions) == trimmed(defaultInstructions)
    }
    /// Empty for the default, so that the user keeps following it.
    public var storedInstructions: String { usesDefault ? "" : trimmed(instructions) }
    public var marker: String? { Self.markers.first { instructions.contains($0) } }
    public var tooLong: Bool { trimmed(instructions).utf16.count > Self.longest }
    public var badThreshold: Bool { !(threshold >= Self.lowest && threshold <= Self.highest) }
    public var noModel: Bool { enabled && modelID.isEmpty }
    public var valid: Bool { marker == nil && !tooLong && !badThreshold && !noModel }

    /// What was typed in the threshold's field; 0, which is refused, when it is no number.
    public static func threshold(typed: String) -> Double {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        return Double(text).flatMap { $0.isFinite ? $0 : nil } ?? 0
    }

    func body(since saved: AutoApprovalDraft) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        if enabled != saved.enabled { body["enabled"] = .bool(enabled) }
        if modelID != saved.modelID { body["decisionModelId"] = modelID.isEmpty ? .null : .string(modelID) }
        if threshold != saved.threshold { body["threshold"] = .number(threshold) }
        if storedInstructions != saved.storedInstructions { body["instructions"] = .string(storedInstructions) }
        let kinds = perClass.filter { saved.perClass[$0.key] != $0.value }
        if !kinds.isEmpty { body["perClass"] = .object(kinds.mapValues(JSONValue.string)) }
        if startStep != saved.startStep { body["sessionStartStep"] = .string(startStep) }
        if startModel != saved.startModel { body["sessionStartModel"] = startModel.isEmpty ? .null : .string(startModel) }
        return body
    }

    /// The server's settings changed from `old` to `new`: what was not edited here follows.
    public mutating func follow(_ new: AutoApprovalDraft, from old: AutoApprovalDraft) {
        if enabled == old.enabled { enabled = new.enabled }
        if modelID == old.modelID { modelID = new.modelID }
        if threshold == old.threshold { threshold = new.threshold }
        if instructions == old.instructions { instructions = new.instructions }
        defaultInstructions = new.defaultInstructions
        for (kind, who) in new.perClass where perClass[kind] == old.perClass[kind] { perClass[kind] = who }
        if startStep == old.startStep { startStep = new.startStep }
        if startModel == old.startModel { startModel = new.startModel }
    }
}

public struct AutoApprovalTest: Decodable, Hashable, Sendable {
    public struct Case: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        /// Judged pass or fail; the others are examples.
        public var key: Bool
        public var expected: String?
        public var got: String
        public var ok: Bool?
    }
    public var passed: Bool
    @Lossy public var cases: [Case]
}

public struct AgentConnectorChoices: Decodable, Hashable, Sendable {
    public struct Option: Decodable, Hashable, Sendable {
        public var key: String
        public var name: String
        public var summary: String?
        public var detail: String?
        /// `switched off`, `needs sign-in` or `same name`.
        public var unavailable: String?
    }
    public struct Computer: Decodable, Hashable, Sendable {
        public var computerId: String
        public var name: String
        @Lossy public var options: [Option]
    }
    @Lossy public var options: [Option]
    @Lossy public var computers: [Computer]
    @Lossy public var selected: [String]
    public var appsToo: Bool
}

public struct ReviewLogEntry: Decodable, Hashable, Sendable, Identifiable {
    public static let outcomes = ["allowed", "escalated", "error", "read-only"]

    public var id: String
    public var time: String
    public var computerId: String
    public var computerName: String?
    public var `class`: String
    public var summary: String
    public var probability: Double?
    public var outcome: String
    public var reason: String?
    public var applied: Bool?
    public var modelId: String?
}

extension CereaClient {
    public func autoApproval() async throws -> AutoApproval {
        try await decode(Call(path: ["agents", "auto-approval"], timeout: 60))
    }

    /// True when the reviewer keeps failing: requests come to the user for now.
    public func autoApprovalDegraded() async throws -> Bool {
        struct Status: Decodable { var degraded: Bool? }
        let status: Status = try await decode(Call(path: ["agents", "auto-approval", "status"], timeout: 60))
        return status.degraded == true
    }

    public func setAutoApproval(_ draft: AutoApprovalDraft, since saved: AutoApprovalDraft) async throws -> AutoApproval {
        try await decode(Call(method: "PATCH", path: ["agents", "auto-approval"],
                              body: try Self.json(draft.body(since: saved)), timeout: 60))
    }

    /// Tries what is in the form on sample actions. Nothing is saved.
    public func testAutoApproval(_ draft: AutoApprovalDraft) async throws -> AutoApprovalTest {
        try await decode(Call(method: "POST", path: ["agents", "auto-approval", "test"],
                              body: try Self.json(["decisionModelId": .string(draft.modelID),
                                                   "threshold": .number(draft.threshold),
                                                   "instructions": .string(draft.storedInstructions)]),
                              timeout: 180))
    }

    public func agentConnectors() async throws -> AgentConnectorChoices {
        try await decode(Call(path: ["agents", "connectors"], timeout: 60))
    }

    public func setAgentConnectors(keys: [String]? = nil, appsToo: Bool? = nil) async throws {
        var body: [String: JSONValue] = [:]
        if let keys { body["keys"] = .array(keys.map(JSONValue.string)) }
        if let appsToo { body["appsToo"] = .bool(appsToo) }
        try await perform(Call(method: "PATCH", path: ["agents", "connectors"], body: try Self.json(body), timeout: 60))
    }

    public func reviewLog(computer: String? = nil, outcome: String? = nil, kind: String? = nil,
                          cursor: String? = nil) async throws -> Page<ReviewLogEntry> {
        var query: [(String, String)] = [("limit", "50")]
        if let computer { query.append(("onComputerId", computer)) }
        if let outcome { query.append(("outcome", outcome)) }
        if let kind { query.append(("class", kind)) }
        if let cursor { query.append(("cursor", cursor)) }
        return try await decode(Call(path: ["agents", "review-log"], query: query))
    }
}
