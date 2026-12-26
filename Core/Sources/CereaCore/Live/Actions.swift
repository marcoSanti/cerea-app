#if os(macOS) || os(Linux)
import Foundation

// What the user can do. Each returns at once.
extension ChatEngine {
    /// nil is a new chat.
    public func open(_ id: String?) { account?.open(id) }
    public func rename(_ id: String, _ title: String) { account?.rename(id, title) }
    public func move(_ id: String, to project: String?) { account?.move(id, project) }
    public func delete(_ id: String, sessions: SessionsDecision = .nothing, deleted: @escaping () -> Void = {}) {
        account?.delete(id, sessions: sessions, deleted: deleted)
    }
    /// The chat is deleted or being deleted.
    public func isDeleted(_ id: String) -> Bool {
        account.map { $0.deletingHere.contains(id) || $0.gone.contains(id) } ?? false
    }
    public func loadEarlier() { account?.loadEarlier() }
    public func loadMoreChats() { account?.loadMoreChats() }
    public func search(_ text: String) { account?.search(text) }
    /// False when nothing was taken and the text should stay in the composer.
    @discardableResult
    public func send(_ text: String) -> Bool { account?.send(text) ?? false }
    /// Sends words the app wrote, such as "Resume": the files the user is adding stay.
    @discardableResult
    public func sendBare(_ text: String) -> Bool { account?.send(text, bare: true) ?? false }
    public func stop() { account?.stopReply() }
    /// Ends the reply, then sends this at once. False when nothing was taken.
    @discardableResult
    public func stopAndSend(_ text: String) -> Bool { account?.stopAndSend(text) ?? false }
    /// Takes a waiting message back into the box.
    public func editWaiting(_ message: String) { account?.takeBack(message, .edit) }
    /// Drops a waiting message.
    public func cancelWaiting(_ message: String) { account?.takeBack(message, .cancel) }
    public func retry(_ message: String) { account?.retry(message) }
    /// False when it was not taken: the words stay in the editor.
    @discardableResult
    public func edit(_ message: String, _ text: String) -> Bool { account?.edit(message, text) ?? false }
    /// Words that did not reach the server, for the composer.
    public func unsentTexts() -> [UnsentText] { (account?.unsentTexts() ?? []) + (agents?.unsentTexts() ?? []) }
    public func showBranch(_ message: String, _ offset: Int) { account?.showBranch(message, offset) }
    public func answer(_ ask: String, action: String, values: [String: [String]]) { account?.answer(ask, action, values) }
    public func selectModel(_ id: String) { account?.selectModel(id) }
    @discardableResult
    public func selectModel(fromLink id: String) -> Bool { account?.selectModel(fromLink: id) ?? false }
    public func selectEffort(_ level: String) { account?.selectEffort(level) }
    public func toggleConnector(_ id: String) { account?.toggleConnector(id) }
    /// `temporary`: a file the app made, removed once it is not needed.
    public func attach(_ files: [(url: URL, type: String)], temporary: Bool = false) { account?.attach(files, temporary: temporary) }
    public func removeAttachment(_ id: String) { account?.removeAttachment(id) }
}
#endif
