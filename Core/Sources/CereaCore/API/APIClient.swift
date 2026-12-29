import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One page of a list. `nextCursor` is nil on the last one.
public struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
    @Lossy public var items: [Item]
    public var nextCursor: String?
    public init(items: [Item], nextCursor: String?) {
        _items = Lossy(wrappedValue: items); self.nextCursor = nextCursor
    }
}

/// The public API v3 of one server, signed in. Every plain request goes through
/// `SignInSession.send`; the endpoints are in extensions.
public struct CereaClient: Sendable {
    public let session: SignInSession
    /// Shared by the copies of this value, so by the followers of one client.
    let replyStreams = StreamPlaces()
    #if DEBUG
    /// For the app's pictures: answers in place of a server.
    var stand: (@Sendable (_ method: String, _ path: String, _ query: [String: String]) -> (status: Int, body: String))?
    #endif

    public init(session: SignInSession) { self.session = session }

    struct Call {
        var method = "GET"
        /// Below the API's base, one entry per segment: an id is never split.
        var path: [String]
        var query: [(String, String?)] = []
        var body: Data?
        var headers: [String: String] = [:]
        var timeout: TimeInterval = 60
        /// Answered once: never repeated behind the caller's back.
        var alone = false
    }

    func request(_ call: Call) async throws -> URLRequest {
        let base = try await session.discovery().apiBase
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw SignInError.unsafeAddress }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        for segment in call.path {
            // "." and ".." would name another route.
            guard segment != ".", segment != "..", !segment.isEmpty else { throw APIError(status: 0, code: Open(.not_found)) }
            path += "/" + FormEncoding.escape(segment)
        }
        c.percentEncodedPath = path
        let query = call.query.compactMap { name, value in value.map { "\(name)=\(FormEncoding.escape($0))" } }
        c.percentEncodedQuery = query.isEmpty ? nil : query.joined(separator: "&")
        guard let url = c.url else { throw SignInError.unsafeAddress }
        var request = URLRequest(url: url)
        request.httpMethod = call.method
        request.timeoutInterval = call.timeout
        // The words the server writes, such as an approval's, are in the app's language, not the Mac's.
        request.setValue(Bundle.main.preferredLocalizations.first ?? "en", forHTTPHeaderField: "Accept-Language")
        for (name, value) in call.headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body = call.body {
            request.httpBody = body
            if call.headers["Content-Type"] == nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        return request
    }

    /// Sends and refuses what the server refused.
    @discardableResult
    func perform(_ call: Call) async throws -> (Data, HTTPURLResponse) {
        #if DEBUG
        if let stand { return try standing(stand, call) }
        #endif
        let (data, response) = try await session.send(try await request(call), alone: call.alone)
        guard response.statusCode < 400 else {
            throw APIError.from(status: response.statusCode, data: data, retryAfter: retryAfter(response))
        }
        return (data, response)
    }

    #if DEBUG
    private func standing(_ stand: @Sendable (String, String, [String: String]) -> (status: Int, body: String),
                          _ call: Call) throws -> (Data, HTTPURLResponse) {
        var query: [String: String] = [:]
        for (name, value) in call.query { query[name] = value }
        let answer = stand(call.method, call.path.joined(separator: "/"), query)
        let data = Data(answer.body.utf8)
        guard let response = HTTPURLResponse(url: session.server, statusCode: answer.status, httpVersion: nil,
                                             headerFields: nil) else { throw SignInError.unsafeAddress }
        guard answer.status < 400 else { throw APIError.from(status: answer.status, data: data, retryAfter: nil) }
        return (data, response)
    }
    #endif

    func decode<T: Decodable>(_ call: Call) async throws -> T {
        let (data, response) = try await perform(call)
        #if DEBUG
        let timed = call.path.last == "messages"
        if timed { OpeningHooks.mark?("answer") }
        defer { if timed { OpeningHooks.mark?("decoded") } }
        #endif
        // A decoding error can quote what it read, so it is not passed on.
        guard let value = try? decodeJSON(T.self, from: data) else {
            throw APIError.unreadable(status: response.statusCode)
        }
        return value
    }

    static func json(_ value: [String: JSONValue]) throws -> Data { try JSONEncoder().encode(value) }

    func page<T: Decodable & Sendable>(_ path: [String], cursor: String?, limit: Int?,
                                       query: [(String, String?)] = []) async throws -> Page<T> {
        try await decode(Call(path: path, query: query + [("cursor", cursor), ("limit", limit.map(String.init))]))
    }
}
