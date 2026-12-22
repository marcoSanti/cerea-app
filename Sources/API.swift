import Foundation

enum APIError: LocalizedError {
    case unauthorized
    case reauth
    case http(Int, String)
    case certificate(UntrustedCertificate)
    case badReply
    var errorDescription: String? {
        switch self {
        case .unauthorized: return "You are signed out."
        case .reauth: return "Sign in again to use agents."
        case .http(let c, let m): return m.isEmpty ? "The server answered \(c)." : m
        case .certificate: return "The server's certificate changed."
        case .badReply: return "The server sent something unexpected."
        }
    }
}

/// Cerea's own web API (`/api/v2` and the conversation routes), called with the signed-in session
/// cookie. The API is the web app's own and not versioned: every reader here is forgiving.
final class API: NSObject, URLSessionDelegate, @unchecked Sendable {
    let server: Server
    private var session: URLSession!
    private let lock = NSLock()
    private var untrusted: UntrustedCertificate?

    init(server: Server) {
        self.server = server
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = .shared
        cfg.timeoutIntervalForRequest = 30
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    // The certificate decision belongs at the session level: iOS delivers server-trust challenges here.
    func urlSession(_ s: URLSession, didReceive ch: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let ps = ch.protectionSpace
        guard ps.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = ps.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        switch CertPins.evaluate(trust, host: ps.host, port: ps.port) {
        case .useDefault: completionHandler(.performDefaultHandling, nil)
        case .accept: completionHandler(.useCredential, URLCredential(trust: trust))
        case .reject: completionHandler(.cancelAuthenticationChallenge, nil)
        case .untrusted(let fp):
            guard server.allowsHost(ps.host) else { return completionHandler(.cancelAuthenticationChallenge, nil) }
            lock.lock(); untrusted = UntrustedCertificate(hostKey: CertPins.hostKey(ps.host, ps.port), fingerprint: fp); lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private func takeUntrusted() -> UntrustedCertificate? { lock.lock(); defer { lock.unlock() }; let u = untrusted; untrusted = nil; return u }

    func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var c = URLComponents(string: server.address.absoluteString + path)!
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                 contentType: String? = nil) -> URLRequest {
        var r = URLRequest(url: url(path, query))
        r.httpMethod = method
        r.httpBody = body
        // The server refuses a form post that does not come from its own origin.
        r.setValue(server.origin, forHTTPHeaderField: "Origin")
        if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return r
    }

    /// The code panel answers a stale sign-in with 401 {code: "reauth_required"}, superjson-wrapped.
    static func isReauth(_ data: Data) -> Bool {
        guard var o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        if let inner = o["json"] as? [String: Any] { o = inner }
        return o["code"] as? String == "reauth_required"
    }

    private func check(_ data: Data, _ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { throw APIError.badReply }
        if http.statusCode == 401 {
            if Self.isReauth(data) { throw APIError.reauth }
            throw APIError.unauthorized
        }
        if !(200..<300).contains(http.statusCode) {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
            throw APIError.http(http.statusCode, msg)
        }
    }

    func perform(_ r: URLRequest) async throws -> Data {
        _ = takeUntrusted()
        do {
            let (data, resp) = try await session.data(for: r)
            try check(data, resp)
            return data
        } catch let e as URLError where e.code == .cancelled || e.code == .secureConnectionFailed || e.code == .serverCertificateUntrusted {
            if let u = takeUntrusted() { throw APIError.certificate(u) }
            throw e
        }
    }

    /// The reply with superjson's wrapper taken off. Dates stay as the ISO strings they are on the wire.
    func json(_ r: URLRequest) async throws -> Any {
        let data = try await perform(r)
        if data.isEmpty { return NSNull() }
        let o = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if let d = o as? [String: Any], d["json"] != nil || d["meta"] != nil { return d["json"] ?? NSNull() }
        return o
    }

    func get(_ path: String, _ query: [URLQueryItem] = []) async throws -> Any {
        try await json(request("GET", path, query: query))
    }

    /// Opens the generation stream: one JSON object per line.
    func stream(_ r: URLRequest) async throws -> URLSession.AsyncBytes {
        _ = takeUntrusted()
        do {
            let (bytes, resp) = try await session.bytes(for: r)
            guard let http = resp as? HTTPURLResponse else { throw APIError.badReply }
            if !(200..<300).contains(http.statusCode) {
                var body = Data(); for try await b in bytes { body.append(b); if body.count > 4096 { break } }
                if http.statusCode == 401 {
                    if Self.isReauth(body) { throw APIError.reauth }
                    throw APIError.unauthorized
                }
                let msg = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["message"] as? String ?? ""
                throw APIError.http(http.statusCode, msg)
            }
            return bytes
        } catch let e as URLError where e.code == .cancelled || e.code == .secureConnectionFailed || e.code == .serverCertificateUntrusted {
            if let u = takeUntrusted() { throw APIError.certificate(u) }
            throw e
        }
    }

    // MARK: Calls

    func user() async throws -> [String: Any]? { try await get("/api/v2/user") as? [String: Any] }

    func models() async throws -> [ModelInfo] {
        let arr = try await get("/api/v2/models") as? [[String: Any]] ?? []
        return arr.compactMap { m in
            guard let id = m["id"] as? String else { return nil }
            if m["unlisted"] as? Bool == true { return nil }
            let name = (m["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (m["name"] as? String) ?? id
            let ex = (m["promptExamples"] as? [[String: Any]] ?? []).compactMap { e -> PromptExample? in
                guard let p = e["prompt"] as? String, !p.isEmpty else { return nil }
                return PromptExample(title: (e["title"] as? String) ?? p, prompt: p)
            }
            return ModelInfo(id: id, name: name, description: m["description"] as? String, examples: ex, multimodal: m["multimodal"] as? Bool ?? false)
        }
    }

    func projects() async -> [ProjectInfo] {
        let o = (try? await get("/api/v2/projects")) as? [String: Any]
        return (o?["data"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["id"] as? String, let n = $0["name"] as? String else { return nil }
            return ProjectInfo(id: id, name: n)
        }
    }

    /// Whether this deployment offers the Agents panel to the signed-in user.
    func agentsEnabled() async -> Bool {
        let o = (try? await get("/api/v2/code/status")) as? [String: Any]
        return (o?["enabled"] as? Bool ?? false) && (o?["signedIn"] as? Bool ?? false)
    }

    func defaultModelId() async -> String? {
        (try? await get("/api/v2/user/settings") as? [String: Any])?["activeModel"] as? String
    }

    func conversations(page: Int, query: String) async throws -> (items: [ConvSummary], hasMore: Bool) {
        var q = [URLQueryItem(name: "p", value: String(page))]
        if !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        let o = try await get("/api/v2/conversations", q) as? [String: Any] ?? [:]
        let items = (o["conversations"] as? [[String: Any]] ?? []).compactMap(ConvSummary.init)
        return (items, o["hasMore"] as? Bool ?? false)
    }

    func conversation(_ id: String) async throws -> ConversationData {
        guard let o = try await get("/api/v2/conversations/\(id)") as? [String: Any],
              let c = ConversationData(o) else { throw APIError.badReply }
        return c
    }

    func createConversation(model: String) async throws -> (id: String, rootMessageId: String) {
        let body = try JSONSerialization.data(withJSONObject: ["model": model])
        let data = try await perform(request("POST", "/conversation", body: body, contentType: "application/json"))
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["conversationId"] as? String else { throw APIError.badReply }
        var root = ""
        if let s = o["conversation"] as? String, let d = s.data(using: .utf8),
           let w = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let c = (w["json"] as? [String: Any]) ?? w as [String: Any]?,
           let r = c["rootMessageId"] as? String { root = r }
        if root.isEmpty { root = try await conversation(id).rootMessageId }
        return (id, root)
    }

    func deleteConversation(_ id: String) async throws {
        _ = try await perform(request("DELETE", "/api/v2/conversations/\(id)"))
    }

    func rename(_ id: String, title: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["title": title])
        _ = try await perform(request("PATCH", "/api/v2/conversations/\(id)", body: body, contentType: "application/json"))
    }

    /// Sends a message under `parentId` and returns the stream of updates.
    func send(conversationId: String, parentId: String, text: String, generationId: String, files: [Attachment] = []) async throws -> URLSession.AsyncBytes {
        let payload: [String: Any] = [
            "inputs": text, "id": parentId, "is_retry": false, "generationId": generationId,
            "timezone": TimeZone.current.identifier,
        ]
        let json = String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
        let boundary = "cerea-\(UUID().uuidString)"
        var body = Data()
        // Each file is a "files" part named "base64;<filename>" whose body is the file as base64 text.
        for f in files {
            let name = f.name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"base64;\(name)\"\r\nContent-Type: \(f.mime)\r\n\r\n".data(using: .utf8)!)
            body.append(f.data.base64EncodedData()); body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"data\"\r\n\r\n\(json)\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        let r = request("POST", "/conversation/\(conversationId)", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
        return try await stream(r)
    }

    func stop(conversationId: String, generationId: String, seen: Int) async {
        let body = try? JSONSerialization.data(withJSONObject: ["generationId": generationId, "seenContentLength": seen])
        _ = try? await perform(request("POST", "/conversation/\(conversationId)/stop-generating", body: body, contentType: "application/json"))
    }
}
