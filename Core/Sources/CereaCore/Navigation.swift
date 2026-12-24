import Foundation

public enum NavigationVerdict: Equatable, Sendable { case allow, openOutside, cancel }

/// How a navigation was started.
public enum NavigationKind: Equatable, Sendable {
    case link        // a clicked link
    case newWindow   // window.open or target=_blank
    case other       // a redirect, a form post, a script, back or forward, the app itself

    /// WebKit reports a server redirect of a clicked link as a clicked link again, so while a
    /// main-frame navigation is still loading (`redirecting`) a "link" counts as part of it.
    public static func of(newWindow: Bool, linkActivated: Bool, redirecting: Bool) -> NavigationKind {
        if newWindow { return .newWindow }
        return linkActivated && !redirecting ? .link : .other
    }
}

extension Server {
    /// Where the web view may go.
    ///
    /// Signing in may pass through hosts nobody can list ahead (a portal that redirects again, a
    /// provider that federates to another domain), so redirects and form posts may then reach any
    /// https host. Links and new windows may not: they stay in the app only for the server, the
    /// sign-in host and the host now shown (`shownHost`), and otherwise open in the browser. The
    /// sign-in view always shows which host is on screen (`addressBar`). None of this widens
    /// certificate exceptions, which stay with `allowsHost`.
    ///
    /// Outside sign-in only the server and the sign-in host load; links elsewhere open in the browser.
    public func navigation(to url: URL, signingIn: Bool, kind: NavigationKind,
                           shownHost: String? = nil) -> NavigationVerdict {
        let scheme = url.scheme?.lowercased() ?? ""
        if ["about", "blob", "data"].contains(scheme) {
            // A new window of these would replace the sign-in page with a page that has no host.
            return signingIn && kind == .newWindow ? .cancel : .allow
        }
        if let host = url.host, Discovery.isSecure(url) {
            if allowsHost(host) { return .allow }
            if signingIn && scheme == "https" {
                if kind == .other { return .allow }
                if let shownHost, Server.bare(shownHost) == Server.bare(host) { return .allow }
            }
        }
        return kind != .other && ["http", "https", "mailto", "tel"].contains(scheme) ? .openOutside : .cancel
    }

    /// What the bar above the sign-in page says about the page on screen: its host and nothing else
    /// of the address. `known` is false when it is neither the server nor its sign-in host.
    public func addressBar(for url: URL?) -> (host: String, known: Bool) {
        guard let url, let host = url.host, !host.isEmpty else { return ("No address", false) }
        return (host.lowercased(), Discovery.isSecure(url) && allowsHost(host))
    }
}
