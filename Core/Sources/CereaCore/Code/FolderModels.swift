#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Opening a folder on a computer, completed as it is typed.
@MainActor
@Observable
public final class AddFolderModel {
    public var path = ""
    public var title = ""
    public private(set) var suggestions: [CodeFolderSuggestion] = []
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String
    @ObservationIgnored private var asked = 0

    public init(_ context: PageContext, computer: String) { self.context = context; self.computer = computer }

    /// The folders that start with what is typed; an empty field offers where to start.
    public func complete() async {
        asked += 1
        let number = asked, client = context.client, computer = computer
        let prefix = path.allSatisfy(\.isWhitespace) ? "" : path
        let found = await context.code { try await client.folderSuggestions(computer: computer, prefix: prefix) }
        guard number == asked else { return }
        switch found {
        case .success(let found): suggestions = found
        // What was typed still stands; only the help is gone.
        case .failure, nil: suggestions = []
        }
    }

    /// A folder on the way to the allowed ones is gone into, any other is the choice.
    public func pick(_ suggestion: CodeFolderSuggestion) {
        path = suggestion.leadsToRoot == true && !suggestion.path.hasSuffix("/") ? suggestion.path + "/" : suggestion.path
    }

    public var ready: Bool { !busy && !path.allSatisfy(\.isWhitespace) }

    public func add() async -> CodeWorkspace? {
        guard ready else { return nil }
        busy = true
        problem = nil
        defer { busy = false }
        let client = context.client, computer = computer
        let at = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await context.code({ try await client.openFolder(computer: computer, path: at, title: name) }) {
        case .success(let made): return made
        case .failure(let found): problem = found
        case nil: break
        }
        return nil
    }
}

/// Making a worktree of a folder, renaming it and taking it off the list.
@MainActor
@Observable
public final class FolderActionsModel {
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    /// Removing the worktree was refused for its changes: the user may force it.
    public private(set) var mayForce = false
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String
    @ObservationIgnored public let folder: String

    public init(_ context: PageContext, computer: String, folder: String) {
        self.context = context; self.computer = computer; self.folder = folder
    }

    private func run<T: Sendable>(_ body: @MainActor () async -> Result<T, CodeProblem>?) async -> T? {
        guard !busy else { return nil }
        busy = true
        problem = nil
        defer { busy = false }
        switch await body() {
        case .success(let value): return value
        case .failure(let found): problem = found
        case nil: break
        }
        return nil
    }

    public func worktree(branch: String, base: String) async -> CodeWorkspace? {
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else { return nil }
        let client = context.client, computer = computer, folder = folder
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return await run { await context.code { try await client.addWorktree(computer: computer, from: folder, branch: branch, base: base) } }
    }

    public func rename(to name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let client = context.client, computer = computer, folder = folder
        return await run { await context.code { try await client.renameFolder(computer: computer, workspace: folder, to: name) } } != nil
    }

    public func remove(worktreeToo: Bool, force: Bool = false) async -> Bool {
        let client = context.client, computer = computer, folder = folder
        let done: Void? = await run { await context.code {
            try await client.removeFolder(computer: computer, workspace: folder, removeWorktree: worktreeToo, force: force)
        } }
        // Changes, or submodules git will not remove without force.
        if let problem, worktreeToo, !force {
            if problem == .worktreeHasChanges { mayForce = true }
            if case .server(let text) = problem, text.contains("submodule") { mayForce = true }
        }
        return done != nil
    }
}

/// Stop using a computer for agents, remove it, and whether the reviewer may answer for it.
@MainActor
@Observable
public final class ComputerActionsModel {
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String

    public init(_ context: PageContext, computer: String) { self.context = context; self.computer = computer }

    private func run(_ body: @escaping @Sendable (CereaClient) async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        problem = nil
        defer { busy = false }
        let client = context.client
        switch await context.code({ try await body(client) }) {
        case .success: return true
        case .failure(let found): problem = found
        case nil: break
        }
        return false
    }

    public func stopUsing() async -> Bool {
        let id = computer
        return await run { try await $0.setAgentUse(computer: id, false) }
    }

    public func remove() async -> Bool {
        let id = computer
        return await run { try await $0.remove(computer: id) }
    }

    public func setNeverReview(_ on: Bool) async -> Bool {
        let id = computer
        return await run { try await $0.setNeverReview(computer: id, on) }
    }
}
#endif
