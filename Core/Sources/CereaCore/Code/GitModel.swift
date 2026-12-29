#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The git of one folder: what changed, staging, committing and branches. There is no push or pull:
/// the computer offers neither.
@MainActor
@Observable
public final class GitModel {
    public private(set) var state: CodeGitState?
    public private(set) var phase = CodePhase.loading
    public private(set) var branches: CodeBranches?
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    /// What the last commit made, or what its hooks printed.
    public private(set) var committed: CodeCommit?
    public private(set) var diffs: [String: Result<CodeGitDiff, CodeProblem>] = [:]
    /// The differences of each diff, cut once when it arrives: a screen draws again at every key.
    public private(set) var hunks: [String: [DiffHunks.Hunk]] = [:]
    public var message = ""

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String
    @ObservationIgnored public let folder: String

    public init(_ context: PageContext, computer: String, folder: String) {
        self.context = context; self.computer = computer; self.folder = folder
    }

    public var staged: [CodeGitState.Change] { (state?.changes ?? []).filter { $0.staged != nil && $0.conflicted != true } }
    public var unstaged: [CodeGitState.Change] { (state?.changes ?? []).filter { $0.unstaged != nil || $0.conflicted == true } }

    public func load() async {
        let client = context.client, computer = computer, folder = folder
        switch await context.code({ try await client.gitState(computer: computer, workspace: folder) }) {
        case .success(let found):
            state = found
            phase = .ready
            diffs = [:]
            hunks = [:]
        case .failure(let failed): if state == nil { phase = .failed(failed) } else { problem = failed }
        case nil: return
        }
    }

    public static func diffKey(_ path: String, staged: Bool) -> String { (staged ? "s/" : "u/") + path }

    public func diff(_ path: String, staged: Bool) async {
        let client = context.client, computer = computer, folder = folder
        guard let result = await context.code({
            try await client.gitDiff(computer: computer, workspace: folder, path: path, staged: staged)
        }) else { return }
        var cut: [DiffHunks.Hunk] = []
        if case .success(let found) = result, found.binary != true, found.large != true {
            cut = await Task.detached { DiffHunks.hunks(old: found.before ?? "", new: found.after ?? "") }.value
        }
        hunks[Self.diffKey(path, staged: staged)] = cut
        diffs[Self.diffKey(path, staged: staged)] = result
    }

    /// One change at a time; what the computer says is read again after each.
    private func act(_ body: () async -> Result<Void, CodeProblem>?) async -> Bool {
        guard !busy else { return false }
        busy = true
        problem = nil
        defer { busy = false }
        switch await body() {
        case .success:
            await load()
            return true
        case .failure(let failed):
            problem = failed
            // It may have happened.
            if failed == .unsure { await load() }
            return false
        case nil: return false
        }
    }

    public func stage(_ changes: [CodeGitState.Change], staged: Bool) async {
        // Taking a rename back out of the index needs both names.
        let paths = changes.flatMap { change in
            if !staged, let from = change.origPath { [change.path, from] } else { [change.path] }
        }
        guard !paths.isEmpty else { return }
        let client = context.client, computer = computer, folder = folder, context = context
        _ = await act {
            var rest = paths[...]
            while !rest.isEmpty {
                let some = Array(rest.prefix(2000))
                rest = rest.dropFirst(some.count)
                let done = await context.code { try await client.gitStage(computer: computer, workspace: folder, paths: some, staged: staged) }
                guard case .success = done else { return done }
            }
            return .success(())
        }
    }

    public var canCommit: Bool {
        !busy && !staged.isEmpty && !message.allSatisfy(\.isWhitespace)
    }

    public func commit() async {
        guard canCommit else { return }
        let client = context.client, computer = computer, folder = folder, text = message, context = context
        committed = nil
        let done = await act {
            switch await context.code({ try await client.gitCommit(computer: computer, workspace: folder, message: text) }) {
            case .success(let commit):
                self.committed = commit
                return .success(())
            case .failure(let problem): return .failure(problem)
            case nil: return nil
            }
        }
        if done { message = "" }
    }

    public func loadBranches() async {
        let client = context.client, computer = computer, folder = folder
        switch await context.code({ try await client.gitBranches(computer: computer, workspace: folder) }) {
        case .success(let found): branches = found
        case .failure(let failed): problem = failed
        case nil: return
        }
    }

    /// Switches to a branch, or makes it from what is checked out.
    @discardableResult
    public func branch(_ name: String, create: Bool) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        let client = context.client, computer = computer, folder = folder, context = context
        return await act {
            switch await context.code({
                try await client.gitBranch(computer: computer, workspace: folder, create: create, name: name)
            }) {
            case .success(let found):
                self.branches = found
                return .success(())
            case .failure(let problem): return .failure(problem)
            case nil: return nil
            }
        }
    }
}
#endif
