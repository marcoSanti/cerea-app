import Foundation

/// What the user has typed and not sent, one per chat. A chat with no id yet has its own.
public struct Drafts: Codable, Equatable, Sendable {
    private var byChat: [String: String] = [:]
    /// Whose they are.
    public private(set) var account: String?
    public static let newChat = ""

    public init() {}

    public subscript(_ chat: String?) -> String {
        get { byChat[chat ?? Self.newChat] ?? "" }
        // Kept as typed, blank lines and spaces included: the field shows what is kept.
        set { byChat[chat ?? Self.newChat] = newValue.isEmpty ? nil : newValue }
    }

    public mutating func remove(_ chat: String) { byChat[chat] = nil }
    public var count: Int { byChat.count }

    /// Signed in as `account`: what another account typed is dropped. True when it was.
    @discardableResult
    public mutating func claim(_ account: String) -> Bool {
        defer { self.account = account }
        guard let held = self.account, held != account else { return false }
        byChat = [:]
        return true
    }

    /// Words that were sent and did not arrive, back where they were typed, after what is there.
    public mutating func giveBack(_ text: String, to chat: String?) {
        let held = self[chat]
        guard !text.isEmpty, held != text, !held.hasSuffix("\n\n" + text), !held.hasPrefix(text + "\n\n") else { return }
        self[chat] = held.allSatisfy(\.isWhitespace) ? text : held + "\n\n" + text
    }

    /// A new chat got its id: what was typed there goes with it.
    public mutating func moved(_ chat: String, to id: String) {
        guard let text = byChat.removeValue(forKey: chat) else { return }
        byChat[id] = text
    }

    /// A starter fills an empty field only.
    public mutating func offer(_ prompt: String, for chat: String?) {
        if self[chat].allSatisfy(\.isWhitespace) { self[chat] = prompt }
    }
}
