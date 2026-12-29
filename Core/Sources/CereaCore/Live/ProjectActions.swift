#if os(macOS) || os(Linux)
import Foundation

extension ChatEngine {
    /// The sidebar's projects, read again after a page changed them.
    public func projectsChanged() async {
        guard let account else { return }
        await account.readProjects()
    }

    /// A chat in a project, made on the server with the model a new chat would take.
    func newChat(in projectID: String, key: String) async -> Result<String, LiveProblem> {
        guard let account else { return .failure(.other) }
        if let problem = await account.readModels() { return .failure(problem) }
        guard let model = account.savedModel else {
            return .failure(.server(""))
        }
        do {
            let made = try await account.client.createConversation(model: model, projectID: projectID, idempotencyKey: key)
            guard !account.closed else { return .failure(.other) }
            succeeded()
            account.chatsChanged()
            return .success(made.id)
        } catch {
            return .failure(problem(error))
        }
    }

    var webSearchDefault: Bool { account?.settings?.webSearchEnabled != false }
}

extension Account {
    func readProjects() async {
        var out: [Project] = []
        var cursor: String?
        for _ in 0..<20 {
            guard case .success(let page) = await attempt({ [cursor] in try await self.client.projects(cursor: cursor) }) else { return }
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        projects = out
        changed()
    }
}

extension PageContext {
    public var webSearchDefault: Bool { engine?.webSearchDefault ?? true }

    public func projectsChanged() async { await engine?.projectsChanged() }

    /// The new chat's id. `key` is kept over a retry so that one chat is made.
    public func newChat(in projectID: String, key: String) async -> Result<String, LiveProblem> {
        await engine?.newChat(in: projectID, key: key) ?? .failure(.other)
    }
}
#endif
