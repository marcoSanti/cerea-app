import Foundation

/// What can go wrong signing in or using a sign-in. No case carries a token, a code or an address.
public enum SignInError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case noPublicAPI
    case signInUnavailable
    case unsafeAddress
    case serverRedirected
    case cancelled
    case timedOut
    case wrongState
    case wrongIssuer
    /// The `error` sign-in came back with, other than `access_denied`.
    case refused(String)
    /// The server will not renew this sign-in: start a new one, without `renewing`.
    case renewalNotPossible
    case codeRefused
    case notSignedIn
    /// The sign-in no longer works: sign in again.
    case signInRequired
    /// The server wants a recent sign-in: start one with this, then repeat the request.
    case reauthRequired(Reauthentication)
    /// Another account (or another sign-in) came back. Nothing was replaced.
    case differentAccount
    /// Who the kept sign-in is for was never learnt, so nobody can be compared with it. Nothing was
    /// replaced.
    case unknownKeptAccount
    /// Discovery names another address than the one asked, so nothing is sent to it.
    case issuerMismatch
    /// Try again later; the tokens are kept. `retryAfter` is in seconds, when the server said.
    case unavailable(retryAfter: TimeInterval?)
    case badResponse(status: Int)
    case storage(String)

    public var description: String {
        switch self {
        case .noPublicAPI: return "This server has no app sign-in (no public API v3). Update Cerea on the server."
        case .signInUnavailable: return "This server does not let apps sign in."
        case .unsafeAddress: return "The server gave an address the app will not use."
        case .serverRedirected: return "The server sent the app somewhere else, so the request was stopped."
        case .cancelled: return "Sign-in was cancelled."
        case .timedOut: return "Sign-in was not finished in time."
        case .wrongState: return "The answer does not belong to this sign-in."
        case .wrongIssuer: return "The answer came from another server, so it was refused."
        case .refused(let code): return "The server refused the sign-in (\(code))."
        case .renewalNotPossible: return "This sign-in cannot be renewed. Sign in again."
        case .codeRefused: return "The server did not accept the sign-in. Start again."
        case .notSignedIn: return "Not signed in."
        case .signInRequired: return "The sign-in has ended. Sign in again."
        case .reauthRequired: return "Sign in again to continue."
        case .differentAccount: return "A different account signed in, so nothing was changed."
        case .unknownKeptAccount: return "Cannot tell whether this is the account signed in before, so nothing was changed."
        case .issuerMismatch: return "The server calls itself by another address. Enter its public address."
        case .unavailable: return "The server cannot be reached right now. Try again."
        case .badResponse(let status): return "The server gave an unexpected answer (\(status))."
        case .storage(let why): return "The sign-in could not be stored: \(why)."
        }
    }

    public var errorDescription: String? { description }
}

/// What a new sign-in needs to renew this one (`max_age` and `sign_in_id`).
public struct Reauthentication: Equatable, Sendable {
    public var maxAge: Int?
    public var signInID: String
}

/// For values that hold secrets: printing and reflection show only the type.
protocol Redacted: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension Redacted {
    public var description: String { "\(Self.self)(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Who a sign-in is for, as `me` says.
public struct SignInAccount: Codable, Equatable, Sendable {
    /// Opaque and stable; a server may not give it yet.
    public var id: String?
    public var username: String?
    public var name: String?
    public var email: String?
    public var avatarUrl: String?

    public init(id: String? = nil, username: String? = nil, name: String? = nil, email: String? = nil,
                avatarUrl: String? = nil) {
        self.id = id
        self.username = username; self.name = name; self.email = email; self.avatarUrl = avatarUrl
    }

    /// Whether both can be the same account. With an id on both sides, the id decides. Else a user
    /// name or e-mail that differs says no, and with neither in common, the name decides.
    func matches(_ other: SignInAccount) -> Bool {
        if let id, let theirs = other.id { return id == theirs }
        var compared = false
        for (a, b) in [(username, other.username), (email, other.email)] {
            guard let a, let b else { continue }
            if a != b { return false }
            compared = true
        }
        return compared || (name != nil && name == other.name)
    }
}

/// `GET /api/v3/me`. Fields the app does not know are ignored; all but `features` may be missing.
public struct Me: Decodable, Equatable, Sendable {
    public struct Client: Decodable, Equatable, Sendable {
        public var kind: String?
        public var appName: String?
        public var deviceName: String?
    }

    public struct Limits: Decodable, Equatable, Sendable {
        public var maxAttachmentBytes: Int?
        public var maxAudioAttachmentBytes: Int?
        public var maxMessageAttachmentsBytes: Int?
        public var maxDocumentBytes: Int?
        public var messagesPerMinute: Int?
        public var maxTranscriptionBytes: Int?
        public var codeRunTimeoutSeconds: Int?
    }

    /// Full addresses of pages only the web interface has. Nil where this user can't open the page, and
    /// both on a server that says nothing of them.
    public struct WebPages: Decodable, Equatable, Sendable {
        public var administration: URL?
        public var console: URL?

        public init(administration: URL? = nil, console: URL? = nil) {
            self.administration = administration
            self.console = console
        }

        private enum Key: String, CodingKey { case administration, console }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func address(_ key: Key) -> URL? {
                guard let text = try? c.decode(String.self, forKey: key), let url = URL(string: text),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      url.host?.isEmpty == false else { return nil }
                return url
            }
            administration = address(.administration)
            console = address(.console)
        }
    }

    public var user: SignInAccount?
    public var version: String?
    public var client: Client?
    public var limits: Limits?
    public var features: [String: Bool]
    public var caveat: String?
    public var webPages: WebPages

    /// Missing means off.
    public func isOn(_ feature: String) -> Bool { features[feature] ?? false }

    private enum Key: String, CodingKey { case user, version, client, limits, features, caveat, webPages }

    private struct Flag: Decodable {
        var value: Bool?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Bool.self) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        user = try c.decodeIfPresent(SignInAccount.self, forKey: .user)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        client = try c.decodeIfPresent(Client.self, forKey: .client)
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits)
        caveat = try? c.decodeIfPresent(String.self, forKey: .caveat)
        webPages = (try? c.decodeIfPresent(WebPages.self, forKey: .webPages)) ?? WebPages()
        features = (try c.decodeIfPresent([String: Flag].self, forKey: .features) ?? [:]).compactMapValues(\.value)
    }
}
