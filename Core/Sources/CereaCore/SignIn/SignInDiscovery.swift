import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `GET <server>/api/v3/discovery`: what a server offers, with every address checked.
public struct SignInDiscovery: Equatable, Sendable {
    public var name: String
    public var issuer: String
    public var apiBase: URL
    public var authorize: URL
    public var token: URL
    public var revoke: URL
    /// The revision of the v3 contract; 0 when the server does not say.
    public var revision: Int = 0

    private struct Wire: Decodable {
        struct SignIn: Decodable {
            var available: Bool
            var authorize: String?
            var token: String?
            var revoke: String?
        }
        struct Version: Decodable { var version: String?; var revision: Int? }
        var name: String?
        var versions: [Version]?
        var apiBasePath: String
        var issuer: String
        var signIn: SignIn
    }

    /// `url` with scheme and host in lower case and no default port.
    static func canonical(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        c.scheme = c.scheme?.lowercased()
        if let host = c.host, host != host.lowercased() { c.host = host.lowercased() }
        if (c.scheme == "https" && c.port == 443) || (c.scheme == "http" && c.port == 80) { c.port = nil }
        return c.url ?? url
    }

    /// What a user typed, as `serverAddress` in the server's `tests/native-client.ts`: https without
    /// a scheme, also for this device; host in lower case and punycode; no default port, query,
    /// fragment or trailing slash; the base path kept. Plain http stays for this device only.
    static func serverAddress(_ typed: String) throws -> URL {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") { text = "https://" + text }
        return canonical(try Discovery.normalize(text))
    }

    /// An address from discovery is a path on the server. Anything that names a scheme or a host,
    /// or resolves to another origin, is refused.
    static func resolve(_ path: String, server: URL) throws -> URL {
        let bytes = Array(path.utf8)
        // Printable ASCII only, so no parser can read it in two ways; and no backslash.
        guard !bytes.isEmpty, bytes.allSatisfy({ $0 > 0x20 && $0 < 0x7f && $0 != UInt8(ascii: "\\") && $0 != UInt8(ascii: "#") }),
              !path.hasPrefix("//"),
              path.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) == nil,
              let base = URL(string: server.absoluteString + "/"),
              let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.user == nil, url.password == nil,
              Server.origin(of: url) == Server.origin(of: server) else { throw SignInError.unsafeAddress }
        return url
    }

    static func parse(_ data: Data, server: URL) throws -> SignInDiscovery {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw SignInError.noPublicAPI }
        let s = wire.signIn
        guard s.available, let authorize = s.authorize, let token = s.token, let revoke = s.revoke else {
            throw SignInError.signInUnavailable
        }
        // Or a hostile server could name an honest one's issuer, send the browser there and be given
        // its code and our verifier (server mix-up). Exactly equal, as RFC 8414 wants.
        guard Data(wire.issuer.utf8) == Data(server.absoluteString.utf8) else { throw SignInError.issuerMismatch }
        var found = try SignInDiscovery(name: wire.name ?? server.host ?? "Cerea", issuer: wire.issuer,
                                   apiBase: resolve(wire.apiBasePath, server: server),
                                   authorize: resolve(authorize, server: server),
                                   token: resolve(token, server: server), revoke: resolve(revoke, server: server))
        found.revision = wire.versions?.first { $0.version == "v3" }?.revision ?? 0
        return found
    }

    /// `server` is the address from `serverAddress`.
    static func fetch(server: URL, http: SignInHTTP) async throws -> SignInDiscovery {
        let data: Data, response: HTTPURLResponse
        do {
            var request = URLRequest(url: server.appendingPathComponent("api/v3/discovery"))
            request.timeoutInterval = http.timeout
            (data, response) = try await http.send(request)
        } catch let error as SignInError {
            throw error
        } catch {
            throw SignInError.unavailable(retryAfter: nil)
        }
        switch response.statusCode {
        case 200: return try parse(data, server: server)
        case 300..<400: throw SignInError.serverRedirected
        case 429, 500..<600: throw SignInError.unavailable(retryAfter: retryAfter(response))
        default: throw SignInError.noPublicAPI
        }
    }
}

/// `Retry-After` in seconds; the date form is not used by Cerea and is ignored.
func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
    response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }.flatMap { $0 >= 0 ? TimeInterval($0) : nil }
}
