#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Keep and Revert over what a session changed. Keep only marks. Revert writes the old text back,
/// and only while the file still holds exactly what is on screen.
@MainActor
@Observable
public final class ReviewModel {
    public enum FileState: Equatable, Sendable { case kept, reverted, partly }

    public private(set) var marks: [String: CodeReviewMark] = [:]
    public private(set) var busy: String?
    public private(set) var conflicts: Set<String> = []
    public private(set) var problems: [String: CodeProblem] = [:]
    /// A mark could not be stored: it shows here and nowhere else.
    public private(set) var marksFailed = false
    public private(set) var files: [AgentFileChange] = []

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef
    /// The message of the turn, or `session`.
    @ObservationIgnored public let turn: String
    @ObservationIgnored private let folder: String
    /// What each file should hold now, as far as this review knows. Nil inside: no such file.
    @ObservationIgnored private var disk: [String: String?] = [:]
    @ObservationIgnored private var stored: [String: CodeReviewMark]?
    /// The differences of each file, cut off the main actor when the changes are read.
    private var known: [String: Cut] = [:]
    @ObservationIgnored private var loads = 0

    private struct Cut: Sendable {
        var old: String
        var new: String
        var hunks: [DiffHunks.Hunk]
    }

    public init(_ context: PageContext, ref: AgentRef, folder: String, turn: String) {
        self.context = context; self.ref = ref; self.folder = folder; self.turn = turn
    }

    /// Takes the changes as they were just read, with the marks of this turn.
    public func load(_ files: [AgentFileChange]) async {
        loads += 1
        let number = loads
        if stored == nil {
            let client = context.client, ref = ref, turn = turn
            switch await context.code({ try await client.reviewMarks(ref, turn: turn) }) {
            case .success(let found): stored = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { _, b in b })
            // Without them everything shows as not yet looked at; they are asked for again next time.
            case .failure: break
            case nil: return
            }
        }
        let before = known
        let cut = await Task.detached { Self.cut(files, reusing: before) }.value
        // A newer reading has taken over.
        guard number == loads else { return }
        absorb(files, cut)
    }

    private nonisolated static func cut(_ files: [AgentFileChange], reusing: [String: Cut]) -> [String: Cut] {
        var out: [String: Cut] = [:]
        for file in files {
            if let kept = reusing[file.path], kept.old.utf8.elementsEqual(file.oldText.utf8),
               kept.new.utf8.elementsEqual(file.newText.utf8) {
                out[file.path] = kept
            } else {
                let hunks = file.hidden == nil ? DiffHunks.hunks(old: file.oldText, new: file.newText) : []
                out[file.path] = Cut(old: file.oldText, new: file.newText, hunks: hunks)
            }
        }
        return out
    }

    private func absorb(_ next: [AgentFileChange], _ cut: [String: Cut]) {
        files = next
        known = cut
        var marks: [String: CodeReviewMark] = [:]
        var disk: [String: String?] = [:]
        for file in next {
            let pair = DiffHunks.pairKey(old: file.oldText, new: file.newText)
            let mark = self.marks[file.path] ?? stored?[file.path]
            let hunks = hunks(file)
            let live = Set(hunks.map(\.key))
            let same = mark?.pair == pair
            let reverted = (mark?.reverted ?? []).filter(live.contains)
            if let mark {
                marks[file.path] = CodeReviewMark(path: file.path, pair: pair, kept: same && mark.kept,
                                                  deleted: same && mark.deleted,
                                                  keptHunks: mark.keptHunks.filter(live.contains), reverted: reverted)
            }
            if same && mark?.deleted == true { disk.updateValue(nil, forKey: file.path) }
            else if file.kind == .deleted && reverted.isEmpty { disk.updateValue(nil, forKey: file.path) }
            else {
                let indices = Set(hunks.filter { reverted.contains($0.key) }.map(\.index))
                disk[file.path] = .some(DiffHunks.applying(reverted: indices, old: file.oldText, new: file.newText))
            }
        }
        self.marks = marks
        self.disk = disk
        conflicts = []
        problems = [:]
    }

    /// Empty until `load` has cut this file: see `ready`.
    public func hunks(_ file: AgentFileChange) -> [DiffHunks.Hunk] {
        ready(file) ? known[file.path]?.hunks ?? [] : []
    }

    public func ready(_ file: AgentFileChange) -> Bool {
        guard let cut = known[file.path] else { return false }
        return cut.old.utf8.elementsEqual(file.oldText.utf8) && cut.new.utf8.elementsEqual(file.newText.utf8)
    }

    public func reverted(_ file: AgentFileChange) -> Set<Int> {
        guard let mark = marks[file.path] else { return [] }
        let all = hunks(file)
        if mark.deleted { return Set(all.map(\.index)) }
        return Set(all.filter { mark.reverted.contains($0.key) }.map(\.index))
    }

    public func state(_ file: AgentFileChange) -> FileState? {
        let total = hunks(file).count, done = reverted(file).count
        if marks[file.path]?.deleted == true || (done > 0 && done >= total) { return .reverted }
        if done > 0 { return .partly }
        return marks[file.path]?.kept == true ? .kept : nil
    }

    public func isKept(_ file: AgentFileChange, hunk: DiffHunks.Hunk) -> Bool {
        marks[file.path]?.keptHunks.contains(hunk.key) == true
    }

    /// Whether "Revert" can be offered. A file the session made is reverted by deleting it.
    public func canRevert(_ file: AgentFileChange, write: Bool, delete: Bool) -> Bool {
        write && !folder.isEmpty && file.hidden == nil && (file.kind != .added || delete)
    }

    // MARK: Keep

    private func mark(_ file: AgentFileChange) -> CodeReviewMark {
        let pair = DiffHunks.pairKey(old: file.oldText, new: file.newText)
        if let mark = marks[file.path], mark.pair == pair { return mark }
        return CodeReviewMark(path: file.path, pair: pair)
    }

    private func put(_ mark: CodeReviewMark) async {
        marks[mark.path] = mark
        stored?[mark.path] = mark
        let client = context.client, ref = ref, turn = turn
        switch await context.code({ try await client.saveReviewMark(ref, turn: turn, mark) }) {
        case .success: marksFailed = false
        case .failure: marksFailed = true
        case nil: break
        }
    }

    public func keep(_ file: AgentFileChange) async {
        var next = mark(file)
        next.kept = true
        await put(next)
    }

    public func keepAll() async {
        for file in files where state(file) != .reverted { await keep(file) }
    }

    public func keep(_ file: AgentFileChange, hunk: DiffHunks.Hunk) async {
        var next = mark(file)
        if !next.keptHunks.contains(hunk.key) { next.keptHunks.append(hunk.key) }
        await put(next)
    }

    // MARK: Revert

    /// The file as it is now and the revision to write against. Nil: it is not what a review can
    /// compare with.
    private func current(_ path: String) async -> Result<(revision: String?, text: String?), CodeProblem>? {
        let client = context.client, computer = ref.computer, folder = folder
        let read = await context.code { try await client.fileContent(computer: computer, workspace: folder, path: path) }
        switch read {
        case .success(let found):
            guard found.kind == "text", found.eof == true, let text = found.content else {
                conflicts.insert(path)
                return nil
            }
            return .success((found.revision, text))
        case .failure(.notFound): return .success((nil, nil))
        case .failure(let problem): return .failure(problem)
        case nil: return nil
        }
    }

    private func holds(_ text: String?, _ path: String) -> Bool {
        let expected = disk[path] ?? nil
        switch (text, expected) {
        case (nil, nil): return true
        // Byte for byte: text that only looks the same is another file.
        case (let a?, let b?): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }

    /// Puts one change, or with nil all of them, back. A file the session made goes through
    /// `deleteCreated` after the user's word.
    public func revert(_ file: AgentFileChange, hunk: DiffHunks.Hunk? = nil) async {
        guard busy == nil, file.kind != .added, file.hidden == nil, !folder.isEmpty else { return }
        let all = hunks(file)
        let next = hunk.map { reverted(file).union([$0.index]) } ?? Set(all.map(\.index))
        let target = DiffHunks.applying(reverted: next, old: file.oldText, new: file.newText)
        let path = file.path
        busy = path
        problems[path] = nil
        defer { busy = nil }
        switch await current(path) {
        case .failure(let problem): problems[path] = problem
        case .success(let now):
            guard holds(now.text, path) else { conflicts.insert(path); return }
            let client = context.client, computer = ref.computer, folder = folder, revision = now.revision
            switch await context.code({
                try await client.saveFile(computer: computer, workspace: folder, path: path, content: target,
                                          baseRevision: revision)
            }) {
            case .success:
                var mark = mark(file)
                mark.reverted = all.filter { next.contains($0.index) }.map(\.key)
                mark.kept = false
                disk[path] = .some(target)
                conflicts.remove(path)
                await put(mark)
            case .failure(.fileChanged): conflicts.insert(path)
            case .failure(let problem): problems[path] = problem
            case nil: break
            }
        case nil: break
        }
    }

    public func deleteCreated(_ file: AgentFileChange) async {
        guard busy == nil, file.kind == .added, file.hidden == nil, !folder.isEmpty else { return }
        let path = file.path
        busy = path
        problems[path] = nil
        defer { busy = nil }
        switch await current(path) {
        case .failure(let problem): problems[path] = problem
        case .success(let now):
            guard holds(now.text, path), let revision = now.revision else { conflicts.insert(path); return }
            let client = context.client, computer = ref.computer, folder = folder
            switch await context.code({
                try await client.deleteFile(computer: computer, workspace: folder, path: path, baseRevision: revision)
            }) {
            case .success:
                var mark = mark(file)
                mark.deleted = true
                mark.kept = false
                disk.updateValue(nil, forKey: path)
                conflicts.remove(path)
                await put(mark)
            case .failure(.fileChanged): conflicts.insert(path)
            case .failure(let problem): problems[path] = problem
            case nil: break
            }
        case nil: break
        }
    }
}
#endif
