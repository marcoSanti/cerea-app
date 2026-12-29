import Foundation

public struct AgentDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let online: Bool
    public let backends: [String]

    /// nil unless the device is paired.
    public init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, (d["status"] as? String) == "paired" else { return nil }
        self.id = id
        name = (d["name"] as? String) ?? "Computer"
        online = d["online"] as? Bool ?? false
        backends = (d["backends"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
}

public struct AgentWorkspace: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let branch: String?

    public init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String else { return nil }
        self.id = id
        name = (o["name"] as? String) ?? id
        branch = o["branch"] as? String
    }
}

/// A session as the web interface's own routes give it, for the iPhone and iPad app.
public struct WebAgentSession: Identifiable, Hashable, Sendable {
    public enum State: String, Sendable { case idle, running, waitingPermission = "waiting-permission", done, error }
    public let id: String
    public let deviceId: String
    public let workspaceId: String
    public var title: String
    public var state: State
    public var updated: Date?
    public var provider: String
    public var isChild: Bool

    public init?(_ a: [String: Any], device: String) {
        guard let id = a["id"] as? String, let ws = a["workspaceId"] as? String else { return nil }
        self.id = id; deviceId = device; workspaceId = ws
        title = (a["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "New session"
        state = State(rawValue: a["state"] as? String ?? "idle") ?? .idle
        updated = parseDate(a["updatedAt"])
        provider = (a["provider"] as? String) ?? ""
        isChild = (a["parentId"] as? String) != nil
    }
}

#if os(iOS)
/// The name the iPhone and iPad app uses. Elsewhere `AgentSession` is the one of Agents/AgentsState.
public typealias AgentSession = WebAgentSession
#endif
