#if os(macOS) || os(Linux)
import Foundation

/// What the screens read on demand inside the open chat.
extension ChatEngine {
    /// The whole text of an artifact's newest version that builds on a deleted one; the chat's items
    /// have it from then on. Nil when it cannot be read.
    public func wholeArtifact(_ identifier: String) async -> String? {
        await account?.wholeArtifact(identifier)
    }

    /// The whole input and output of a call the server had cut. Nil when it cannot be read.
    public func wholeTool(message: String, tool: String) async -> (arguments: String?, result: String?)? {
        guard let account, let id = account.openID,
              let updates = try? await account.client.toolUpdates(conversation: id, message: message) else { return nil }
        let mine = updates.compactMap { update in update.tool.flatMap { $0.uuid == tool ? $0 : nil } }
        guard !mine.isEmpty else { return nil }
        let call = mine.compactMap { $0.call ?? $0.result?.call }.first { $0.parameters?.isEmpty == false }
        let result = mine.compactMap(\.result).last
        let text = result?.message ?? result?.outputs.flatMap(TranscriptBuilder.text) ?? mine.compactMap(\.message).last
        return (call?.parameters.map { TranscriptBuilder.pretty(.object($0)) }, text)
    }
}

extension ChatEngine {
    /// Goes on after a reply that failed: an ordinary message under it, as the web interface sends.
    /// What is attached to the next message stays there.
    public func continueReply(_ id: String, saying text: String) {
        account?.continueReply(id, saying: text)
    }

    /// Switches the chat to another model, then asks the reply again.
    public func retry(_ id: String, model: String) {
        account?.retry(id, model: model)
    }

    /// The same with another thinking level.
    public func retry(_ id: String, effort: String) {
        account?.retry(id, effort: effort)
    }

    /// Stops a reply's wait, so it goes on now.
    public func wake(_ message: String) async -> Bool {
        guard let account, let id = account.openID else { return false }
        do {
            try await account.client.wakeReply(conversation: id, message: message)
            return true
        } catch {
            return false
        }
    }

    /// What an answer cost, when the server can say.
    public func cost(of message: String) async -> MessageCost? {
        guard let account, let chat = account.openChat, !chat.isNew else { return nil }
        return try? await account.client.cost(conversation: chat.id, message: message)
    }
}

extension Account {
    func continueReply(_ id: String, saying text: String) {
        guard let chat = openChat, chat.loaded, !streaming, chat.tree[id]?.role.known == .assistant else { return }
        chat.moves += 1
        add(PendingSend(message: OutgoingMessage(conversationID: chat.id, text: text, parentID: id)), to: chat)
    }
}
#endif
