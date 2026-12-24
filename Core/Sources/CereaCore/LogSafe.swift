import Foundation

/// An address as it may be written to a log: never its query, fragment or user, which can hold
/// sign-in codes. Data and other opaque addresses give their scheme only.
public func loggable(_ url: URL?) -> String {
    guard let url else { return "nil" }
    guard url.host != nil, var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
        return "\(url.scheme ?? "?"):"
    }
    c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
    return String((c.string ?? "?").prefix(120))
}

/// An error as it may be logged: its domain and code. Its text and user info can quote addresses.
public func loggable(_ error: Error) -> String {
    let e = error as NSError
    return "\(e.domain) \(e.code)"
}
