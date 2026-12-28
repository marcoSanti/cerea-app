import Foundation

/// One of the user's computers, as the Connectors page shows it.
public struct ComputerListing: Decodable, Sendable, Identifiable, Redacted {
    public struct Agents: Decodable, Sendable {
        public var used: Bool?
        public var switchable: Bool?
        public var reason: String?
    }

    public struct Offered: Decodable, Sendable {
        public struct Server: Decodable, Sendable, Identifiable {
            /// The connector's id.
            public var id: String
            public var name: String
            public var state: String?
            public var detail: String?
        }
        @Lossy public var servers: [Server]
        /// `ready`, `busy`, `offline` or `problem`.
        public var browser: String?
        public var browserDefault: Bool?
        public var browserReason: String?
    }

    public var id: String
    public var name: String
    /// `computer`, `cloud_environment` or `browser`.
    public var kind: String?
    public var system: String?
    /// Waits for the user's confirmation.
    public var pending: Bool?
    public var enrollAgain: String?
    public var removable: Bool?
    public var online: Bool?
    public var lastSeenAt: String?
    @Soft public var agents: Agents?
    @Soft public var connectors: Offered?
}

extension CereaClient {
    public func computerListings(cursor: String? = nil) async throws -> Page<ComputerListing> {
        try await page(["computers"], cursor: cursor, limit: 100)
    }

    /// Approves a computer that only offers connectors. One that runs agents is confirmed in the browser.
    public func confirm(computer id: String) async throws {
        try await perform(Call(method: "POST", path: ["computers", "confirm"], body: try Self.json(["id": .string(id)])))
    }

    /// A one-time code for a computer this user is turning coding agents on for: a galopin started
    /// with it needs no confirmation in the browser. Works for 15 minutes. Older servers have none.
    public func pairingCode() async throws -> String {
        struct Answer: Decodable { var code: String }
        let answer: Answer = try await decode(Call(method: "POST", path: ["computers", "pairing-code"]))
        return answer.code
    }

    public func setAgentUse(computer id: String, _ used: Bool) async throws {
        try await perform(Call(method: "PATCH", path: ["computers"],
                               body: try Self.json(["id": .string(id), "agents": .bool(used)])))
    }

    /// Whether the reviewer may never answer for this computer.
    public func setNeverReview(computer id: String, _ never: Bool) async throws {
        try await perform(Call(method: "PATCH", path: ["computers"],
                               body: try Self.json(["id": .string(id), "neverReview": .bool(never)])))
    }

    public func setDefaultBrowser(computer id: String?) async throws {
        try await perform(Call(method: "PUT", path: ["browser", "default"],
                               body: try Self.json(["computerId": id.map(JSONValue.string) ?? .null])))
    }

}
