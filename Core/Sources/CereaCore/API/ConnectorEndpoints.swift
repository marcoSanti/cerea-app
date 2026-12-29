import Foundation

/// One connector with what its settings screen needs. Unknown fields and values are kept or left out,
/// never a failure.
public struct ConnectorInfo: Decodable, Hashable, Sendable, Identifiable {
    public struct Auth: Decodable, Hashable, Sendable {
        /// `none`, `key`, `own_key`, `oauth` or `managed`.
        public var type: String?
        public var header: String?
        public var clientId: String?
        public var ownClient: Bool?
        public var clientSecretStored: Bool?
        @Lossy public var scopes: [String]
        @Lossy public var scopesSupported: [String]
    }

    public struct Settings: Decodable, Hashable, Sendable {
        public var description: String?
        public var url: String?
        public var manageable: Bool?
        public var appsAllowed: Bool?
        @Soft public var auth: Auth?
        public var connected: Bool?
        public var credentialStored: Bool?
        public var canSignIn: Bool?
        public var keyRefused: Bool?
        public var keyHelpText: String?
        public var keyHelpUrl: String?
        public var lastError: String?
        public var checkedAt: String?
    }

    public var id: String
    public var name: String
    /// `deployment`, `personal` or `computer`.
    public var kind: String?
    public var enabled: Bool
    public var locked: Bool?
    /// `ready`, `needs_sign_in`, `name_clash` or `unavailable`.
    public var status: String?
    @Lossy public var tools: [Connector.Tool]
    /// Not for a computer's: `computer` says about those.
    public var detail: Settings?
    public var computer: Connector.Place?

    private enum Key: String, CodingKey { case id, name, kind, enabled, locked, status, tools, detail, computer }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        _tools = try c.decode(Lossy<Connector.Tool>.self, forKey: .tools)
        computer = try? c.decodeIfPresent(Connector.Place.self, forKey: .computer)
        // The list nests the settings under `detail`; the other calls put them beside the rest.
        if let nested = try? c.decodeIfPresent(Settings.self, forKey: .detail) { detail = nested }
        else { detail = (try? Settings(from: decoder)).flatMap { $0.url == nil ? nil : $0 } }
    }
}

/// A connector the user adds. What is secret is kept only until it is sent, and shows in no description.
public struct ConnectorDraft: Equatable, Sendable, Redacted {
    public enum SignInKind: String, CaseIterable, Sendable {
        case automatic = "auto", none, key, ownApp = "oauth_client"
    }

    public var name = ""
    public var url = ""
    public var about = ""
    public var kind = SignInKind.automatic
    public var key = ""
    public var header = ""
    public var prefix = ""
    public var clientID = ""
    public var clientSecret = ""
    public var scopes = ""
    public var appsAllowed = true
    /// A client secret is stored on the server. It is never read back.
    public private(set) var secretStored = false
    /// The client has no secret: the stored one is dropped, and none is sent.
    public var noSecret = false
    public init() {}

    /// As it stands, to change it. Secrets are never read back.
    public init(_ connector: ConnectorInfo) {
        name = connector.name
        url = connector.detail?.url ?? ""
        about = connector.detail?.description ?? ""
        let auth = connector.detail?.auth
        switch auth?.type {
        case "none": kind = .none
        case "key": kind = .key
        case "oauth" where auth?.ownClient == true: kind = .ownApp
        default: kind = .automatic
        }
        header = auth?.header ?? ""
        clientID = auth?.clientId ?? ""
        secretStored = auth?.clientSecretStored == true
        scopes = (auth?.scopes ?? []).joined(separator: " ")
        appsAllowed = connector.detail?.appsAllowed != false
    }

    public var scopeList: [String] { scopes.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// The server replaces the whole client when the address or the client ID changes: a secret it
    /// has stored would be lost unless it is typed again.
    public func secretNeeded(from before: ConnectorDraft) -> Bool {
        kind == .ownApp && before.kind == .ownApp && before.secretStored && !noSecret && clientSecret.isEmpty
            && (clientID.trimmingCharacters(in: .whitespacesAndNewlines) != before.clientID || address != before.url)
    }

    /// Enough to be sent: a new one needs its secret, a changed one may keep it unless its client or
    /// address changed.
    public func complete(new: Bool, from before: ConnectorDraft? = nil) -> Bool {
        guard !name.allSatisfy(\.isWhitespace), !url.allSatisfy(\.isWhitespace) else { return false }
        switch kind {
        case .key: return !new || !key.isEmpty
        case .ownApp:
            if !new, let before, secretNeeded(from: before) { return false }
            return !clientID.allSatisfy(\.isWhitespace)
        default: return true
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var address: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var client: [String: JSONValue] {
        var auth: [String: JSONValue] = ["type": .string("oauth_client"),
                                         "clientId": .string(clientID.trimmingCharacters(in: .whitespacesAndNewlines))]
        // A client sent without one replaces the stored client and its secret.
        if !noSecret, !clientSecret.isEmpty { auth["clientSecret"] = .string(clientSecret) }
        return auth
    }

    var creation: [String: JSONValue] {
        var body: [String: JSONValue] = ["name": .string(trimmedName), "url": .string(address),
                                         "description": .string(about)]
        var auth: [String: JSONValue] = ["type": .string(kind.rawValue)]
        switch kind {
        case .key:
            auth["key"] = .string(key)
            if !header.isEmpty { auth["header"] = .string(header) }
            if !prefix.isEmpty { auth["prefix"] = .string(prefix) }
        case .ownApp: auth = client
        default: break
        }
        body["auth"] = .object(auth)
        if !scopeList.isEmpty, kind == .automatic || kind == .ownApp {
            body["scopes"] = .array(scopeList.map(JSONValue.string))
        }
        return body
    }

    /// Only what differs from `before`; a secret only when one was typed.
    func change(from before: ConnectorDraft) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        if trimmedName != before.name { body["name"] = .string(trimmedName) }
        if address != before.url { body["url"] = .string(address) }
        if about != before.about { body["description"] = .string(about) }
        if scopeList != before.scopeList { body["scopes"] = .array(scopeList.map(JSONValue.string)) }
        if appsAllowed != before.appsAllowed { body["appsAllowed"] = .bool(appsAllowed) }
        switch kind {
        case .none where before.kind != .none:
            body["auth"] = .object(["type": .string("none")])
        case .key where !key.isEmpty || header != before.header || !prefix.isEmpty || before.kind != .key:
            var auth: [String: JSONValue] = ["type": .string("key")]
            if !key.isEmpty { auth["key"] = .string(key) }
            if header != before.header { auth["header"] = .string(header.isEmpty ? "Authorization" : header) }
            if !prefix.isEmpty { auth["prefix"] = .string(prefix) }
            body["auth"] = .object(auth)
        // A new address for a client given by hand must come with it.
        case .ownApp where clientID != before.clientID || !clientSecret.isEmpty || address != before.url
            || (noSecret && before.secretStored):
            body["auth"] = .object(client)
        default: break
        }
        return body
    }
}

extension CereaClient {
    /// Every connector, with what a settings screen needs.
    public func connectorInfos(cursor: String? = nil) async throws -> Page<ConnectorInfo> {
        try await page(["connectors"], cursor: cursor, limit: 100, query: [("include", "detail")])
    }

    /// One in full; a computer's lists its tools as they are now.
    public func connectorInfo(_ id: String) async throws -> ConnectorInfo {
        try await decode(Call(path: ["connectors", "detail"], query: [("id", id)]))
    }

    public func createConnector(_ draft: ConnectorDraft) async throws -> ConnectorInfo {
        try await decode(Call(method: "POST", path: ["connectors"], body: try Self.json(draft.creation)))
    }

    public func changeConnector(_ id: String, _ draft: ConnectorDraft, from before: ConnectorDraft) async throws {
        var body = draft.change(from: before)
        body["id"] = .string(id)
        try await perform(Call(method: "PATCH", path: ["connectors"], body: try Self.json(body)))
    }

    public func deleteConnector(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["connectors"], query: [("id", id)]))
    }

    public func checkConnector(_ id: String) async throws -> ConnectorInfo {
        try await decode(Call(method: "POST", path: ["connectors", "check"], body: try Self.json(["id": .string(id)]),
                              timeout: 120))
    }

    public func signOutConnector(_ id: String) async throws -> ConnectorInfo {
        try await decode(Call(method: "POST", path: ["connectors", "sign-out"], body: try Self.json(["id": .string(id)])))
    }

    /// The user's own key. Nil tries the stored one again.
    public func putConnectorKey(_ id: String, key: String?) async throws -> ConnectorInfo {
        var body: [String: JSONValue] = ["id": .string(id)]
        if let key { body["key"] = .string(key) }
        return try await decode(Call(method: "PUT", path: ["connectors", "key"], body: try Self.json(body), timeout: 120))
    }
}
