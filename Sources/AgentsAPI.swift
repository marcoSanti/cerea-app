import Foundation

struct AgentDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let online: Bool
    let backends: [String]
}

struct AgentWorkspace: Identifiable, Hashable {
    let id: String
    let name: String
    let branch: String?
}

struct AgentSession: Identifiable, Hashable {
    enum State: String { case idle, running, waitingPermission = "waiting-permission", done, error }
    let id: String
    let deviceId: String
    let workspaceId: String
    var title: String
    var state: State
    var updated: Date?
    var provider: String
    var isChild: Bool
}

/// The Agents panel's calls. Each names its device (`?device=`); the server checks it is the caller's own.
extension API {
    private func code(_ method: String, _ path: String, device: String? = nil, body: [String: Any]? = nil) -> URLRequest {
        var q: [URLQueryItem] = []
        if let device { q.append(URLQueryItem(name: "device", value: device)) }
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return request(method, "/api/v2/code/" + path, query: q, body: data, contentType: data == nil ? nil : "application/json")
    }

    func codeDevices() async throws -> [AgentDevice] {
        let o = try await get("/api/v2/code/devices") as? [String: Any] ?? [:]
        return (o["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? String, (d["status"] as? String) == "paired" else { return nil }
            let backends = (d["backends"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return AgentDevice(id: id, name: (d["name"] as? String) ?? "Computer", online: d["online"] as? Bool ?? false, backends: backends)
        }
    }

    func codeWorkspaces(_ device: String) async throws -> [AgentWorkspace] {
        let o = try await json(code("GET", "v1/workspaces", device: device)) as? [String: Any] ?? [:]
        return (o["workspaces"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["id"] as? String else { return nil }
            return AgentWorkspace(id: id, name: ($0["name"] as? String) ?? id, branch: $0["branch"] as? String)
        }
    }

    func codeSessions(_ device: String) async throws -> [AgentSession] {
        let o = try await json(code("GET", "v1/agents", device: device)) as? [String: Any] ?? [:]
        return (o["agents"] as? [[String: Any]] ?? []).compactMap { Self.session($0, device: device) }
    }

    static func session(_ a: [String: Any], device: String) -> AgentSession? {
        guard let id = a["id"] as? String, let ws = a["workspaceId"] as? String else { return nil }
        let title = (a["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "New session"
        return AgentSession(id: id, deviceId: device, workspaceId: ws, title: title,
                            state: AgentSession.State(rawValue: a["state"] as? String ?? "idle") ?? .idle,
                            updated: parseDate(a["updatedAt"]), provider: (a["provider"] as? String) ?? "",
                            isChild: (a["parentId"] as? String) != nil)
    }

    func codeCreate(device: String, workspace: String, provider: String, posture: String) async throws -> AgentSession {
        let o = try await json(code("POST", "v1/agents", device: device,
                                    body: ["workspaceId": workspace, "provider": provider, "posture": posture])) as? [String: Any]
        guard let a = o?["agent"] as? [String: Any], let s = Self.session(a, device: device) else { throw APIError.badReply }
        return s
    }

    func codeSend(device: String, id: String, text: String) async throws {
        _ = try await perform(code("POST", "v1/agents/\(id)/messages", device: device,
                                   body: ["text": text, "messageId": UUID().uuidString.lowercased()]))
    }

    func codeCancel(device: String, id: String) async throws {
        _ = try await perform(code("POST", "v1/agents/\(id)/cancel", device: device, body: [:]))
    }

    func codeReply(device: String, id: String, requestId: String, decision: String, child: String?) async throws {
        var b: [String: Any] = ["decision": decision]
        if let child { b["childSessionId"] = child }
        _ = try await perform(code("POST", "v1/agents/\(id)/permissions/\(requestId)", device: device, body: b))
    }

    func codeStream(device: String, id: String, lastEventId: String?) async throws -> URLSession.AsyncBytes {
        var r = code("GET", "agents/\(id)/stream", device: device)
        r.timeoutInterval = 3600
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let lastEventId { r.setValue(lastEventId, forHTTPHeaderField: "Last-Event-ID") }
        return try await stream(r)
    }

    /// Where to sign in again when the 7-day sign-in is stale, relative to the server's address.
    func codeReauthPath() async -> String? {
        let o = try? await get("/api/v2/code/status") as? [String: Any]
        guard let p = o?["reauthPath"] as? String else { return nil }
        let base = server.address.path
        return base.isEmpty || !p.hasPrefix(base) ? p : String(p.dropFirst(base.count))
    }
}

extension API {
    func codeQuestionReply(device: String, id: String, requestId: String, accept: Bool, answers: [[String]], child: String?) async throws {
        var b: [String: Any] = ["decision": accept ? "accept" : "decline"]
        if accept { b["answers"] = answers }
        if let child { b["childSessionId"] = child }
        _ = try await perform(request("POST", "/api/v2/code/v1/agents/\(id)/questions/\(requestId)",
                                      query: [URLQueryItem(name: "device", value: device)],
                                      body: try JSONSerialization.data(withJSONObject: b), contentType: "application/json"))
    }
}

extension API {
    /// Whether the sign-in is recent enough for the agents (the server asks for one within 7 days).
    func codeFresh() async -> Bool {
        ((try? await get("/api/v2/code/status")) as? [String: Any])?["fresh"] as? Bool ?? false
    }
}
