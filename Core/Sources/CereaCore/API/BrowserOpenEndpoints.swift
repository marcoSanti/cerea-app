import Foundation

/// A computer whose browser is ready, as "Open browser…" offers it.
public struct BrowserChoice: Decodable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var `default`: Bool?

    public init(id: String, name: String, isDefault: Bool? = nil) {
        (self.id, self.name, self.default) = (id, name, isDefault)
    }
}

extension CereaClient {
    /// The default first. The server says not found where browser use is off.
    public func browserComputers(conversation: String?) async throws -> [BrowserChoice] {
        var found: [BrowserChoice] = []
        var cursor: String?
        repeat {
            let next: Page<BrowserChoice> = try await page(["browser", "computers"], cursor: cursor, limit: 100,
                                                           query: [("conversationId", conversation)])
            found += next.items
            cursor = next.nextCursor
        } while cursor != nil && found.count < 500
        return found
    }

    /// A page in that computer's browser, blank without an address. With a conversation, its next
    /// browsing continues on that page.
    public func openBrowser(computer id: String, address: String?, conversation: String?) async throws {
        var body: [String: JSONValue] = ["computerId": .string(id)]
        if let address { body["url"] = .string(address) }
        if let conversation { body["conversationId"] = .string(conversation) }
        try await perform(Call(method: "POST", path: ["browser", "open"], body: try Self.json(body), timeout: 120))
    }
}

#if os(macOS) || os(Linux)
extension ChatEngine {
    /// None where browser use is off, none is ready, or they cannot be read.
    public func browserComputers() async -> [BrowserChoice] {
        guard let account else { return [] }
        return (try? await account.client.browserComputers(conversation: account.startedChatID)) ?? []
    }

    /// Nil when the page is open. Otherwise the server's sentence, empty when it gave none.
    public func openBrowser(on computer: String, address: String) async -> String? {
        guard let account else { return "" }
        let written = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await account.client.openBrowser(computer: computer, address: written.isEmpty ? nil : written,
                                                 conversation: account.startedChatID)
            return nil
        } catch {
            return (error as? APIError)?.detail ?? ""
        }
    }
}

extension Account {
    fileprivate var startedChatID: String? { openChat.flatMap { $0.isNew ? nil : $0.id } }
}
#endif
