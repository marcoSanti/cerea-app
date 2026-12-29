import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which server a pairing belongs to, read from the credential file galopin wrote. A pairing counts
/// only when both the Cerea address and the sign-in provider match. Port of Cerea's pairing.ts.
public enum Pairing: Equatable, Sendable {
    case none
    case ok
    case other(address: String)

    public struct Credentials: Equatable, Sendable {
        public var cerea: String?
        public var issuer: String?
        public var clientID: String?
        /// `connectors`, or nil for a coding-agent computer.
        public var mode: String?
        public var engine: String?

        public init(cerea: String? = nil, issuer: String? = nil, clientID: String? = nil, mode: String? = nil, engine: String? = nil) {
            self.cerea = cerea; self.issuer = issuer; self.clientID = clientID; self.mode = mode; self.engine = engine
        }

        /// Every address of a server or identity provider the file records, for redaction.
        public static func addresses(_ path: String) -> [String] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
            return ["cerea_origin", "issuer", "token_endpoint", "revocation_endpoint", "gateway"].compactMap { o[$0] as? String }
        }

        /// Only the fields that name the server are read; the tokens stay in the file.
        public static func read(_ path: String) -> Credentials? {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return Credentials(cerea: o["cerea_origin"] as? String, issuer: o["issuer"] as? String,
                               clientID: o["client_id"] as? String, mode: o["mode"] as? String, engine: o["engine"] as? String)
        }
    }

    public struct Server: Equatable, Sendable {
        /// The chat's address (origin and base path), what galopin enrols with.
        public var address: String
        public var origin: String
        public var identityProvider: String
        public var issuer: String?
        public var clientID: String?
        public var gateway: String?

        public init(address: String, origin: String, identityProvider: String, issuer: String? = nil, clientID: String? = nil,
                    gateway: String? = nil) {
            self.address = address; self.origin = origin; self.identityProvider = identityProvider
            self.issuer = issuer; self.clientID = clientID; self.gateway = gateway
        }
    }

    public static func check(_ credentials: Credentials?, server: Server) -> Pairing {
        guard let c = credentials else { return .none }
        let other = Pairing.other(address: c.cerea ?? c.issuer ?? "another server")
        guard let cerea = c.cerea.flatMap(origin(of:)) else {
            // An older enrolment recorded no Cerea address: the exact issuer AND client id, or nothing.
            guard let a = c.issuer, let b = server.issuer, let x = c.clientID, let y = server.clientID,
                  trimSlashes(a) == trimSlashes(b), x == y else { return other }
            return .ok
        }
        if cerea != server.origin { return other }
        if let issuer = c.issuer.flatMap(origin(of:)), issuer != server.identityProvider { return other }
        return .ok
    }

    public static func check(credentialsFile: String, server: Server) -> Pairing {
        guard FileManager.default.fileExists(atPath: credentialsFile) else { return .none }
        guard let c = Credentials.read(credentialsFile) else { return .other(address: "another server") }
        return check(c, server: server)
    }

    /// The id galopin keeps for this computer (`machine-id` beside credentials.json).
    public static func machineID(credentialsFile: String) -> String? {
        let file = (credentialsFile as NSString).deletingLastPathComponent + "/machine-id"
        let text = (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// galopin was refused for good: the `revoked` marker beside the credentials names this
    /// computer's machine id.
    public static func revoked(credentialsFile: String) -> Bool {
        let file = (credentialsFile as NSString).deletingLastPathComponent + "/revoked"
        let text = (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text != nil && text == machineID(credentialsFile: credentialsFile)
    }

    static func trimSlashes(_ s: String) -> String {
        var s = s
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// `scheme://host[:port]`, the default port left out (what a browser's URL.origin gives).
    public static func origin(of address: String) -> String? {
        guard let c = URLComponents(string: address), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(),
              !host.isEmpty else { return nil }
        let standard = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        let port = c.port.flatMap { $0 == standard ? nil : ":\($0)" } ?? ""
        let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(shown)\(port)"
    }
}

/// Asking a server who it is, the way the desktop app does: GET <address>/galopin/enroll.json.
public enum ServerProbe {
    static func isLoopback(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) }

    /// https only (http for this computer's loopback), no user name or password, no query or fragment.
    public static func normalize(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var c = URLComponents(string: text), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(),
              !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        if !(scheme == "https" || (scheme == "http" && isLoopback(host))) { return nil }
        c.scheme = scheme
        c.query = nil
        c.fragment = nil
        return c.string.map(Pairing.trimSlashes)
    }

    /// The addresses to try: the path the user gave and only that, else the root then /chat.
    public static func candidates(_ normalized: String) -> [String] {
        guard let c = URLComponents(string: normalized) else { return [] }
        return c.path.isEmpty || c.path == "/" ? [normalized, normalized + "/chat"] : [normalized]
    }

    /// Reads enroll.json: public facts only. The issuer must be https (or loopback).
    public static func server(address: String, enrollJSON data: Data) -> Pairing.Server? {
        guard data.count <= 64 * 1024, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let issuer = o["issuer"] as? String, let clientID = o["clientId"] as? String, !clientID.isEmpty,
              let checked = URLComponents(string: issuer), let host = checked.host,
              checked.scheme == "https" || (checked.scheme == "http" && isLoopback(host)),
              let origin = Pairing.origin(of: address), let provider = Pairing.origin(of: issuer) else { return nil }
        return Pairing.Server(address: address, origin: origin, identityProvider: provider, issuer: issuer, clientID: clientID,
                              gateway: o["gateway"] as? String)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private final class Box: @unchecked Sendable { var server: Pairing.Server? }

    /// Blocks (at most about `timeout` per candidate): call it off the main thread.
    public static func find(_ input: String, timeout: TimeInterval = 8) -> Pairing.Server? {
        guard let normalized = normalize(input) else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for address in candidates(normalized) {
            guard let url = URL(string: address + "/galopin/enroll.json") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            let done = DispatchSemaphore(value: 0)
            let box = Box()
            session.dataTask(with: request) { data, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200, let data { box.server = server(address: address, enrollJSON: data) }
                done.signal()
            }.resume()
            if done.wait(timeout: .now() + timeout + 1) == .success, let found = box.server { return found }
        }
        return nil
    }

    /// The sign-in address galopin printed (`authorize-url: …`), if it is one the app will open: on
    /// the server's identity provider, returning to this computer's loopback. Port of autoPair.ts.
    public static func signInURL(line: String, identityProvider: String) -> URL? {
        guard line.hasPrefix("authorize-url: ") else { return nil }
        let text = String(line.dropFirst("authorize-url: ".count)).trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), Pairing.origin(of: text) == identityProvider,
              let back = URLComponents(string: text)?.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
              let c = URLComponents(string: back), c.scheme == "http", c.host == "127.0.0.1", c.user == nil, c.password == nil
        else { return nil }
        return url
    }
}
