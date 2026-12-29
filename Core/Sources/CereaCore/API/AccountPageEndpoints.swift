import Foundation

/// A public link to an artifact. Its address is not listed: the server keeps only a hash of it.
public struct SharedLink: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var type: String?
    public var conversationId: String?
    public var conversationTitle: String?
    /// A text artifact's identifier, or a file's name.
    public var artifactId: String?
    /// The version the link shows, of a text artifact.
    @Whole public var version: Int?
    /// `conversation` or `agent`.
    public var source: String?
    /// `signed_in` or `anyone`.
    public var audience: String
    public var expiresAt: String?
    /// `active`, `expired` or `revoked`.
    public var status: String
    @Whole public var views: Int?
    public var createdAt: String?
}

public struct SharedLinkList: Decodable, Hashable, Sendable {
    @Lossy public var items: [SharedLink]
    /// False: no link opens, and none can be made.
    public var enabled: Bool?
}

/// What a link was made to, or changed to. `url` comes only with a new address, and only this once.
public struct SharedLinkResult: Decodable, Hashable, Sendable {
    public var share: SharedLink
    public var url: String?
}

extension CereaClient {
    /// The latest 500.
    public func sharedLinks() async throws -> SharedLinkList {
        try await decode(Call(path: ["shares"], query: [("limit", "500")]))
    }

    /// A new link: `target` names the artifact (`kind` and its ids).
    public func createSharedLink(_ target: [String: JSONValue], audience: String, expiryDays: Int?) async throws -> SharedLinkResult {
        var body = target
        body["audience"] = .string(audience)
        body["expiryDays"] = expiryDays.map { .int($0) } ?? .null
        return try await decode(Call(method: "POST", path: ["shares"], body: try Self.json(body)))
    }

    /// Only what is given changes. `expiryDays`: `.some(nil)` is no expiry.
    public func updateSharedLink(_ id: String, audience: String? = nil, expiryDays: Int?? = nil,
                                 toLatest: Bool = false, latestMessage: String? = nil,
                                 rotate: Bool = false) async throws -> SharedLinkResult {
        var body: [String: JSONValue] = [:]
        if let audience { body["audience"] = .string(audience) }
        if let expiryDays { body["expiryDays"] = expiryDays.map { .int($0) } ?? .null }
        if toLatest { body["toLatest"] = .bool(true) }
        if toLatest, let latestMessage { body["messageId"] = .string(latestMessage) }
        if rotate { body["rotate"] = .bool(true) }
        return try await decode(Call(method: "PATCH", path: ["shares", id], body: try Self.json(body)))
    }

    public func revokeSharedLink(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["shares", id]))
    }
}
