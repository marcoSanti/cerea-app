import Foundation

/// Where this device is, rounded to about a kilometre before it leaves it.
public struct DeviceLocation: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// Metres.
    public var accuracy: Int?

    public init(latitude: Double, longitude: Double, accuracy: Double? = nil) {
        self.latitude = (latitude * 100).rounded() / 100
        self.longitude = (longitude * 100).rounded() / 100
        self.accuracy = accuracy.flatMap { $0 >= 0 && $0 <= 1e7 ? Int($0.rounded()) : nil }
    }

    var json: JSONValue {
        var out: [String: JSONValue] = ["lat": .number(latitude), "lon": .number(longitude)]
        if let accuracy { out["accuracy"] = .int(accuracy) }
        return .object(out)
    }
}

/// Sends over the real routes. A send whose answer was lost is sent again with the same ids, which
/// the server answers as the first: the message is never there twice.
public struct APISender: MessageSender {
    private let client: CereaClient
    private let pacing: Pacing
    /// Sends of one message before giving up.
    private let attempts: Int
    private let timeZone: String
    /// Asked once for each send. Nil when the user's setting is not this device's location.
    var location: (@Sendable () async -> DeviceLocation?)?

    public init(client: CereaClient, pacing: Pacing = .real, attempts: Int = 4,
                timeZone: String = TimeZone.current.identifier) {
        self.client = client; self.pacing = pacing; self.attempts = attempts; self.timeZone = timeZone
    }

    public func send(_ message: OutgoingMessage) async throws -> SentMessage {
        try await send(message, waiting: {})
    }

    public func send(_ message: OutgoingMessage, waiting: @escaping @Sendable () async -> Void) async throws -> SentMessage {
        var attempt = 1
        // The same for every try.
        let place = await location?()
        while true {
            try Task.checkCancellation()
            do {
                return try await client.post(message, timeZone: timeZone, location: place)
            } catch {
                guard attempt < attempts, let wait = Self.repeatable(error) else { throw error }
                await waiting()
                try await pacing.sleep(pacing.delay(asked: wait, attempt: attempt - 1))
                attempt += 1
            }
        }
    }

    /// Nil: give up. Else what the server asked to wait, if it did. Only where the answer does not
    /// say whether the message was taken, or says to come back.
    static func repeatable(_ error: any Error) -> TimeInterval?? {
        if let error = error as? SignInError, case .unavailable(let wait) = error { return .some(wait) }
        if let error = error as? APIError {
            if [502, 503, 504].contains(error.status) { return .some(error.retryAfter) }
            // An answer that could not be read may have been a success.
            if error.code == .bad_response { return .some(nil) }
        }
        return nil
    }
}

extension CereaClient {
    /// One POST of a message. The reply then runs on the server.
    func post(_ message: OutgoingMessage, timeZone: String,
              location: DeviceLocation? = nil) async throws -> SentMessage {
        // Nothing this app can run itself, so no `abilities`.
        var body: [String: JSONValue] = [
            "mode": .string(message.mode.rawValue), "replyId": .string(message.replyID),
            "timezone": .string(timeZone),
        ]
        if let location { body["location"] = location.json }
        if message.mode != .retry {
            if message.dictated { body["dictated"] = .bool(true) }
            body["messageId"] = .string(message.messageID)
            if !message.text.isEmpty { body["text"] = .string(message.text) }
            if !message.uploadIDs.isEmpty { body["uploads"] = .array(message.uploadIDs.map(JSONValue.string)) }
            if !message.files.isEmpty {
                body["files"] = .array(message.files.map { .object(["fileId": .string($0.fileID), "versionId": .string($0.versionID)]) })
            }
        }
        if message.mode == .send {
            if let parent = message.parentID { body["parentId"] = .string(parent) }
        } else if let target = message.targetID {
            body["targetId"] = .string(target)
        }
        // Keys in one order, so a repeat is the same bytes.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try await decode(Call(method: "POST", path: ["conversations", message.conversationID, "messages"],
                                     body: try encoder.encode(body)))
    }

    /// Stops one reply; safe to repeat. With `lastEvent` the text is cut to what those events gave.
    public func stopReply(conversation id: String, message: String, lastEvent: Int? = nil) async throws {
        var body: [String: JSONValue] = [:]
        if let lastEvent { body["lastEvent"] = .int(lastEvent) }
        try await perform(Call(method: "POST", path: ["conversations", id, "messages", message, "stop"],
                               body: try Self.json(body)))
    }

    /// Ends the wait of a reply that waits on a timer.
    public func wakeReply(conversation id: String, message: String) async throws {
        try await perform(Call(method: "POST", path: ["conversations", id, "messages", message, "wake"]))
    }
}
