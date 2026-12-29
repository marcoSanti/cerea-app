#if os(macOS) || os(Linux)
import Foundation

extension ChatEngine {
    /// The open chat as it is shown, read whole from the server: every message of the branch, and
    /// with tool calls also what the server had cut from them. Nil, with a notice, when it cannot
    /// be read.
    public func export(includeToolCalls: Bool) async -> ChatExport? {
        guard let account, let chat = account.openChat, !chat.isNew, let leaf = chat.path.last?.id else { return nil }
        let id = chat.id, title = chat.conversation?.title ?? ""
        let model = chat.conversation.map { conversation in
            account.models.first { $0.id == conversation.model }?.name
                ?? account.customModels.first { $0.id == conversation.model }?.name ?? conversation.model
        }
        let client = account.client
        // Through the account: an answer that comes after a sign-out is nobody's.
        switch await account.attempt({ () -> [Message] in
            var found: [Message] = [], cursor: String?
            repeat {
                let page = try await client.messages(conversation: id, leaf: leaf, cursor: cursor, limit: 100)
                found += page.items
                cursor = page.nextCursor
            } while cursor != nil && found.count < 20_000
            var messages = MessageTree(found).path(to: leaf).messages
            if includeToolCalls {
                for index in messages.indices where messages[index].updates.contains(where: { $0.tool?.truncated == true }) {
                    let whole = try await client.toolUpdates(conversation: id, message: messages[index].id)
                    if !whole.isEmpty {
                        messages[index].updates = whole + messages[index].updates.filter { $0.tool == nil && $0.codeExecution == nil }
                    }
                }
            }
            return messages
        }) {
        case .success(let messages):
            return ChatExport(id: id, title: title, model: model, messages: messages, includeToolCalls: includeToolCalls)
        case .failure(let error):
            show(.download, problem(error))
            return nil
        case nil: return nil
        }
    }
}
#endif
