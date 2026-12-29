#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A project's files: adding, pinning, retrying, removing, and following those being prepared.
@MainActor
@Observable
public final class ProjectFilesModel {
    public private(set) var items: [ProjectFile] = []
    public private(set) var phase = ListPhase.loading
    public private(set) var usedChars = 0
    public private(set) var maxPinnedChars: Int?
    public private(set) var maxFiles: Int?
    public private(set) var maxFileBytes: Int?
    /// Files with a request on its way.
    public private(set) var working: Set<String> = []
    public var problem: LiveProblem?
    @ObservationIgnored public private(set) var adder: FileAdder!

    @ObservationIgnored private var fixed = false
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let id: String
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private var reads = 0

    public init(_ context: PageContext, project id: String,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.context = context
        self.id = id
        self.sleep = sleep
        adder = FileAdder(context) { [weak self] upload in await self?.put(upload) ?? nil }
    }

    public var preparing: Bool { items.contains { $0.status.known == .pending } }

    public func load() async {
        guard !fixed else { return }
        reads += 1
        let read = reads
        var out: [ProjectFile] = []
        var cursor: String?
        for _ in 0..<20 {
            let answer = await context.attempt { [client = context.client, id, cursor] in
                try await client.projectFiles(id, cursor: cursor)
            }
            guard read == reads, let answer else { return }
            switch answer {
            case .success(let page):
                out += page.items
                usedChars = page.usedChars ?? 0
                maxPinnedChars = page.maxPinnedChars
                maxFiles = page.maxFiles
                maxFileBytes = page.maxFileBytes
                cursor = page.nextCursor
            case .failure(let error):
                if phase != .loaded { phase = .failed(error) }
                return
            }
            if cursor == nil { break }
        }
        items = out
        phase = .loaded
    }

    /// Reads the list again while a file is being prepared.
    public func follow() async {
        while preparing {
            do { try await sleep(3) } catch { return }
            await load()
        }
    }

    public func add(_ files: [URL]) {
        problem = nil
        adder.take(files, maxBytes: maxFileBytes, room: maxFiles.map { max($0 - items.count, 0) })
    }

    private func put(_ upload: String) async -> LiveProblem? {
        let answer = await context.attempt { [client = context.client, id] in try await client.addProjectFile(id, uploadID: upload) }
        switch answer {
        case .success(let file):
            reads += 1
            items.removeAll { $0.id == file.id }
            items.append(file)
            phase = .loaded
            return nil
        case .failure(let error): return error
        case nil: return nil
        }
    }

    public func pin(_ file: ProjectFile, _ pinned: Bool) async {
        await act(file) { [id] client in _ = try await client.pinProjectFile(file.id, project: id, pinned) }
    }

    public func retry(_ file: ProjectFile) async {
        await act(file) { [id] client in _ = try await client.retryProjectFile(file.id, project: id) }
    }

    public func remove(_ file: ProjectFile) async {
        await act(file) { [id] client in try await client.deleteProjectFile(file.id, project: id) }
    }

    private func act(_ file: ProjectFile, _ call: @escaping @Sendable (CereaClient) async throws -> Void) async {
        guard !working.contains(file.id) else { return }
        working.insert(file.id)
        defer { working.remove(file.id) }
        problem = nil
        let answer = await context.attempt { [client = context.client] in try await call(client) }
        if case .failure(let error)? = answer { problem = error }
        // The server counts what is pinned.
        if answer != nil { await load() }
    }

    #if DEBUG
    public func fill(_ page: ProjectFiles, adding: [FileAdder.Item] = []) {
        fixed = true
        items = page.items
        usedChars = page.usedChars ?? 0
        maxPinnedChars = page.maxPinnedChars
        maxFiles = page.maxFiles
        maxFileBytes = page.maxFileBytes
        phase = .loaded
        adder.fill(adding)
    }
    #endif
}

/// The notes every chat of a project reads.
@MainActor
@Observable
public final class ProjectNotesModel {
    public private(set) var items: [ProjectNote] = []
    public private(set) var phase = ListPhase.loading
    public private(set) var maxNotes: Int?
    public private(set) var maxNoteChars = 2000
    public private(set) var maxPromptChars: Int?
    public private(set) var busy = false
    public var problem: LiveProblem?
    /// What is being written: a new note, or one rewritten.
    public var draft = ""
    public var editing: String?
    public var edited = ""

    @ObservationIgnored private var fixed = false
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let id: String

    public init(_ context: PageContext, project id: String) {
        self.context = context
        self.id = id
    }

    /// Oldest first, as the server lists them.
    public func load() async {
        guard !fixed else { return }
        var out: [ProjectNote] = []
        var cursor: String?
        for _ in 0..<20 {
            let answer = await context.attempt { [client = context.client, id, cursor] in
                try await client.projectNotes(id, cursor: cursor)
            }
            switch answer {
            case .success(let page):
                out += page.items
                maxNotes = page.maxNotes
                maxNoteChars = page.maxNoteChars ?? maxNoteChars
                maxPromptChars = page.maxPromptChars
                cursor = page.nextCursor
            case .failure(let error):
                if phase != .loaded { phase = .failed(error) }
                return
            case nil: return
            }
            if cursor == nil { break }
        }
        items = out
        phase = .loaded
    }

    public var full: Bool { maxNotes.map { items.count >= $0 } ?? false }

    /// The oldest notes that no longer fit into a prompt, as the web works it out.
    public var omitted: Set<String> {
        guard let maxPromptChars else { return [] }
        var used = 0
        var out: Set<String> = []
        for note in items.reversed() {
            used += note.text.utf16.count
            if used > maxPromptChars { out.insert(note.id) }
        }
        return out
    }

    public func fits(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf16.count <= maxNoteChars
    }

    /// True when saved, so the field can be emptied.
    public func add(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fits(text), !full else { return false }
        return await send { [id] client in _ = try await client.addProjectNote(text, project: id) }
    }

    public func change(_ note: ProjectNote, _ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fits(text) else { return false }
        return await send { [id] client in _ = try await client.changeProjectNote(note.id, project: id, text: text) }
    }

    public func delete(_ note: ProjectNote) async {
        _ = await send { [id] client in try await client.deleteProjectNote(note.id, project: id) }
    }

    private func send(_ call: @escaping @Sendable (CereaClient) async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        problem = nil
        let answer = await context.attempt { [client = context.client] in try await call(client) }
        switch answer {
        case .success: await load(); return true
        case .failure(let error): problem = error
        case nil: break
        }
        return false
    }

    #if DEBUG
    public func fill(_ page: ProjectNotes) {
        fixed = true
        items = page.items
        maxNotes = page.maxNotes
        maxNoteChars = page.maxNoteChars ?? maxNoteChars
        maxPromptChars = page.maxPromptChars
        phase = .loaded
    }
    #endif
}

/// The search index over a project's past chats.
@MainActor
@Observable
public final class PastChatsModel {
    public private(set) var index: PastChatsIndex?
    public private(set) var busy = false
    public var problem: LiveProblem?

    @ObservationIgnored private var fixed = false
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let id: String
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void

    public init(_ context: PageContext, project id: String,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.context = context
        self.id = id
        self.sleep = sleep
    }

    public var indexing: Bool { index?.state.known == .indexing }

    /// How many chats another model would read again: more than none is asked about first.
    public var toReindex: Int { (index?.indexed ?? 0) + (index?.indexing ?? 0) + (index?.failed ?? 0) }

    public func load() async {
        guard !fixed else { return }
        let answer = await context.attempt { [client = context.client, id] in try await client.pastChats(id) }
        switch answer {
        case .success(let found): index = found
        case .failure(let error): if index == nil { problem = error }
        case nil: break
        }
    }

    public func follow() async {
        while indexing {
            do { try await sleep(3) } catch { return }
            await load()
        }
    }

    public func reindex(model: String? = nil) async {
        await send { [id] client in try await client.reindexPastChats(id, model: model) }
    }

    public func retry() async {
        await send { [id] client in try await client.retryPastChats(id) }
    }

    private func send(_ call: @escaping @Sendable (CereaClient) async throws -> PastChatsIndex) async {
        guard !busy, index?.canManage == true else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let answer = await context.attempt { [client = context.client] in try await call(client) }
        switch answer {
        case .success(let found): index = found
        case .failure(let error): problem = error
        case nil: break
        }
    }

    #if DEBUG
    public func fill(_ index: PastChatsIndex) {
        fixed = true
        self.index = index
    }
    #endif
}
#endif
