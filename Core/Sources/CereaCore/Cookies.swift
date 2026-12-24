import Foundation

extension Server {
    /// Whether a cookie from the sign-in web view is one for this server, and so may be copied for
    /// the native calls: its domain takes in the server's host, its path covers the server's path or
    /// lies under it, and a secure cookie has a secure connection to go on. The identity provider's
    /// own cookies stay in the web view.
    public func takesCookie(domain: String, path: String, secure: Bool) -> Bool {
        guard let host = address.host.map(Server.bare) else { return false }
        if domain.hasPrefix(".") {              // a domain cookie: that domain and all under it
            let parent = Server.bare(String(domain.dropFirst()))
            guard !parent.isEmpty, host == parent || host.hasSuffix("." + parent) else { return false }
        } else {                                // a host-only cookie
            guard Server.bare(domain) == host else { return false }
        }
        if secure && !Discovery.isSecure(address) { return false }
        let base = address.path.isEmpty ? "/" : address.path
        let cookie = path.isEmpty ? "/" : path
        return Server.pathMatches(base, cookie) || Server.pathMatches(cookie, base)
    }

    /// RFC 6265's path match: is a cookie for `cookiePath` sent with a request for `path`?
    private static func pathMatches(_ path: String, _ cookiePath: String) -> Bool {
        if path == cookiePath { return true }
        guard path.hasPrefix(cookiePath) else { return false }
        return cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).first == "/"
    }
}
