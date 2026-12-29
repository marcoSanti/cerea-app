import Foundation

// Messages sent while a reply runs, which wait on the server for it to end (contract revision 4).

public enum WaitingState: String, Sendable { case waiting, sending, held, sent }

/// An upload a waiting message holds.
public struct WaitingUpload: Decodable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var type: String?
    public var size: Int?
}

/// A file the chat already had, which a waiting message holds.
public struct WaitingFileRef: Decodable, Hashable, Sendable {
    public var fileId: String
    public var versionId: String
}

/// A message that waits, or what one held when it was taken back (which has no state).
public struct WaitingMessage: Decodable, Hashable, Sendable, Identifiable {
    public struct Refusal: Decodable, Hashable, Sendable {
        public var code: String
        public var detail: String?
    }

    public var id: String
    public var waitsFor: String
    public var text: String?
    @Lossy public var uploads: [WaitingUpload]
    @Lossy public var files: [WaitingFileRef]
    public var dictated: Bool?
    public var state: Open<WaitingState>?
    /// While it is being sent: the id its user message will have.
    public var sentMessageId: String?
    /// Why it was not sent, while it is held.
    public var refusal: Refusal?
}

/// A message to put in a chat's queue. The same id and content again is answered with the same message.
struct NewWaitingMessage: Equatable, Sendable {
    var id: String
    var waitsFor: String
    var text: String
    var uploadIDs: [String]
    var dictated: Bool
}

extension CereaClient {
    public func waitingMessages(conversation id: String) async throws -> [WaitingMessage] {
        struct Answer: Decodable { @Lossy var items: [WaitingMessage] }
        let answer: Answer = try await decode(Call(path: ["conversations", id, "waiting-messages"]))
        return answer.items
    }

    func addWaitingMessage(_ message: NewWaitingMessage, conversation id: String, timeZone: String,
                           location: DeviceLocation?) async throws -> WaitingMessage {
        var body: [String: JSONValue] = [
            "messageId": .string(message.id), "waitsFor": .string(message.waitsFor), "timezone": .string(timeZone),
        ]
        if !message.text.isEmpty { body["text"] = .string(message.text) }
        if !message.uploadIDs.isEmpty { body["uploads"] = .array(message.uploadIDs.map(JSONValue.string)) }
        if message.dictated { body["dictated"] = .bool(true) }
        if let location { body["location"] = location.json }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try await decode(Call(method: "POST", path: ["conversations", id, "waiting-messages"],
                                     body: try encoder.encode(body)))
    }

    /// Takes one back and answers what it held, once. `conflict`: it is being sent; `not_found`: there
    /// is none (also: taken back already).
    /// `take` (revision 5) names the withdrawal: asked again within ten minutes it answers the same.
    func withdrawWaitingMessage(_ message: String, conversation id: String, take: String? = nil) async throws -> WaitingMessage {
        try await decode(Call(method: "DELETE", path: ["conversations", id, "waiting-messages", message],
                              query: [("take", take)], alone: true))
    }

    /// An upload's bytes, read back from a message that was taken back.
    func uploadContent(_ id: String) async throws -> Data {
        try await perform(Call(path: ["uploads", id, "content"], timeout: 120)).0
    }
}
