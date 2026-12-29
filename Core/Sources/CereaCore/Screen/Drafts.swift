import Foundation

/// What the user has typed and not sent, one per chat. A chat with no id yet has its own.
public struct Drafts: Codable, Equatable, Sendable {
    private var byChat: [String: String] = [:]
    /// Whose they are.
    public private(set) var account: String?
    /// Words that only this device had when last saved, by the engine.
    public var kept: [UnsentText]?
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
        kept = nil
        return true
    }

    /// Words that were sent and did not arrive, back where they were typed, after what is there.
    public mutating func giveBack(_ text: String, to chat: String?) {
        let held = self[chat]
        guard !text.isEmpty, held != text, !held.hasSuffix("\n\n" + text), !held.hasPrefix(text + "\n\n") else { return }
        self[chat] = held.allSatisfy(\.isWhitespace) ? text : held + "\n\n" + text
    }

    /// A message that was taken back, before what is typed there; after `earlier`, what came back
    /// before it, where the box still begins with that.
    public mutating func putBack(_ text: String, to chat: String?, after earlier: String? = nil) {
        guard !text.isEmpty else { return }
        let held = self[chat]
        if held.allSatisfy(\.isWhitespace) {
            self[chat] = text
        } else if let earlier, held == earlier || held.hasPrefix(earlier + "\n\n") {
            self[chat] = earlier + "\n\n" + text + held.dropFirst(earlier.count)
        } else {
            self[chat] = text + "\n\n" + held
        }
    }

    /// At launch: what only this device had when it ended goes back into the boxes, and what was
    /// typed for a chat that was never made goes to the new chat's.
    public mutating func recover() {
        for chat in byChat.keys.filter({ $0.hasPrefix("new-") }).sorted() {
            giveBack(byChat.removeValue(forKey: chat) ?? "", to: nil)
        }
        leave(kept ?? [])
    }

    /// The app ends or starts: words go back into their boxes, but those the server may hold stay
    /// kept, for it to be asked about once signed in.
    public mutating func leave(_ unsent: [UnsentText]) {
        for item in unsent where item.messageID == nil {
            giveBack(item.text, to: item.chatID?.hasPrefix("new-") == true ? nil : item.chatID)
        }
        let named = unsent.filter { $0.messageID != nil }
        kept = named.isEmpty ? nil : named
    }

    /// What is kept of `account`'s with a message's id.
    public func saved(for account: String) -> [UnsentText] {
        guard self.account == nil || self.account == account else { return [] }
        return (kept ?? []).filter { $0.messageID != nil }
    }

    /// The chat was deleted elsewhere: what was typed for it goes to the new chat's box.
    public mutating func abandon(_ chat: String) {
        giveBack(byChat.removeValue(forKey: chat) ?? "", to: nil)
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
