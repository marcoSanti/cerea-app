#if os(macOS) || os(Linux)
import Foundation

// What the user can do. Each returns at once.
extension ChatEngine {
    /// nil is a new chat.
    public func open(_ id: String?) { account?.open(id) }
    public func rename(_ id: String, _ title: String) { account?.rename(id, title) }
    public func move(_ id: String, to project: String?) { account?.move(id, project) }
    public func delete(_ id: String) { account?.delete(id) }
    public func loadEarlier() { account?.loadEarlier() }
    public func loadMoreChats() { account?.loadMoreChats() }
    public func search(_ text: String) { account?.search(text) }
    /// False when nothing was taken and the text should stay in the composer.
    @discardableResult
    public func send(_ text: String) -> Bool { account?.send(text) ?? false }
    public func stop() { account?.stopReply() }
    public func retry(_ message: String) { account?.retry(message) }
    /// False when it was not taken: the words stay in the editor.
    @discardableResult
    public func edit(_ message: String, _ text: String) -> Bool { account?.edit(message, text) ?? false }
    /// Words that did not reach the server, for the composer.
    public func unsentTexts() -> [UnsentText] { account?.unsentTexts() ?? [] }
    public func showBranch(_ message: String, _ offset: Int) { account?.showBranch(message, offset) }
    public func answer(_ ask: String, action: String, values: [String: [String]]) { account?.answer(ask, action, values) }
    public func selectModel(_ id: String) { account?.selectModel(id) }
    public func selectEffort(_ level: String) { account?.selectEffort(level) }
    public func toggleConnector(_ id: String) { account?.toggleConnector(id) }
    /// `temporary`: a file the app made, removed once it is not needed.
    public func attach(_ files: [(url: URL, type: String)], temporary: Bool = false) { account?.attach(files, temporary: temporary) }
    public func removeAttachment(_ id: String) { account?.removeAttachment(id) }
}
#endif
