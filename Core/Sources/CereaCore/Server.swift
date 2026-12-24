import Foundation

/// A Cerea deployment the user chose.
public struct Server: Codable, Equatable, Sendable {
    public var address: URL      // scheme, host and base path, no trailing slash
    public var idp: URL          // sign-in provider's (or portal's) origin, as discovery found it
    public var name: String
    public var issuer: URL?      // behind a portal: the sign-in provider's origin, learnt after passing it

    public init(address: URL, idp: URL, name: String, issuer: URL? = nil) {
        self.address = address; self.idp = idp; self.name = name; self.issuer = issuer
    }

    /// With the sign-in origin that `enroll.json` gave once the portal let the app through; nil when
    /// there is nothing to learn (not https, or a host already allowed). The portal stays allowed.
    public func learning(issuer origin: URL) -> Server? {
        guard origin.scheme == "https", let host = origin.host, !allowsHost(host) else { return nil }
        var s = self
        s.issuer = origin
        return s
    }

    public var origin: String { Server.origin(of: address) }

    /// Exactly the server's host or a sign-in host (the portal's or the provider's). No sibling or parent-domain matching: the last
    /// two labels of chat.example.co.uk are all of .co.uk.
    public func allowsHost(_ host: String) -> Bool {
        let h = Server.bare(host)
        return [address.host, idp.host, issuer?.host].contains { $0.map(Server.bare) == h }
    }

    public static func origin(of url: URL) -> String {
        var host = url.host.map(bare) ?? ""
        if host.contains(":") { host = "[\(host)]" }     // IPv6
        var s = "\(url.scheme ?? "")://\(host)"
        if let p = url.port { s += ":\(p)" }
        return s
    }

    static func bare(_ host: String) -> String {
        host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
    }
}

public struct ServerError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ m: String) { message = m }
}

/// The parts of finding a server that need no web view; the requests themselves are in the app.
public enum Discovery {
    public static func isLoopback(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasSuffix(".localhost")
    }

    /// https anywhere, http only to this device.
    public static func isSecure(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        return url.scheme == "https" || (url.scheme == "http" && isLoopback(host))
    }

    /// Turns what the user typed into a canonical address, or throws a plain-language error.
    public static func normalize(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw ServerError("Enter the address of your Cerea.") }
        if text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) == nil {
            var host = text.split(whereSeparator: { "/:?#".contains($0) }).first.map(String.init) ?? text
            if text.hasPrefix("["), let end = text.firstIndex(of: "]") { host = String(text[...end]) }
            text = (isLoopback(host) ? "http://" : "https://") + text
        }
        guard var c = URLComponents(string: text), let host = c.host, !host.isEmpty else {
            throw ServerError("That is not an address.")
        }
        if c.user != nil || c.password != nil {
            throw ServerError("The address cannot contain a user name or password.")
        }
        c.scheme = c.scheme?.lowercased()
        guard c.scheme == "https" || (c.scheme == "http" && isLoopback(host)) else {
            throw ServerError("The address must start with https:// (http:// only works for this device).")
        }
        c.query = nil; c.fragment = nil
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url else { throw ServerError("That is not an address.") }
        return url
    }

    /// The server behind a portal that answered somewhere else. Only the portal's origin is kept:
    /// its path and query can carry sign-in codes.
    public static func behindPortal(_ address: URL, redirectedTo: URL) throws -> Server {
        let host = address.host ?? "that address"
        guard isSecure(redirectedTo), let portal = URL(string: Server.origin(of: redirectedTo)) else {
            throw ServerError("\(host) sent the app to an address that is not secure, so it cannot be used.")
        }
        return Server(address: address, idp: portal, name: host)
    }

    /// The sign-in provider's origin from `galopin/enroll.json`.
    public static func signInOrigin(_ facts: [String: Any], host: String) throws -> URL {
        guard let issuer = facts["issuer"] as? String, facts["clientId"] is String else {
            throw ServerError("\(host) is not a Cerea (it did not give its sign-in settings).")
        }
        guard let iss = URL(string: issuer), isSecure(iss), let origin = URL(string: Server.origin(of: iss)) else {
            throw ServerError("\(host) gave a sign-in address that is not secure, so it cannot be used.")
        }
        return origin
    }

    /// Where a Cerea may be when only a site was typed: as typed, the manifest's start page, then /chat.
    public static func candidates(for typed: URL, startURL: String?) throws -> [URL] {
        var out = [typed]
        if let startURL, let u = URL(string: startURL, relativeTo: typed.appendingPathComponent("")),
           Server.origin(of: u.absoluteURL) == Server.origin(of: typed),
           let first = u.absoluteURL.path.split(separator: "/").first {
            out.append(try normalize("\(Server.origin(of: typed))/\(first)"))
        }
        out.append(try normalize("\(Server.origin(of: typed))/chat"))
        var seen = Set<URL>()
        return out.filter { seen.insert($0).inserted }
    }
}
