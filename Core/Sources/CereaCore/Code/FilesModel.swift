#if os(macOS) || os(Linux)
import Foundation
import Observation

/// One open file of the explorer.
public struct CodeOpenFile: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case loading, text, image, other, failed(CodeProblem) }
    public var path: String
    public var kind = Kind.loading
    /// What was last read or saved.
    public var text = ""
    /// What was typed and is not saved.
    public var draft: String? = nil
    public var revision: String? = nil
    public var size = 0
    /// Bytes read so far; less than `size` when there is more to load.
    public var read = 0
    public var image: Data? = nil
    public var saving = false
    public var problem: CodeProblem? = nil
    /// The file changed on the computer while there were unsaved edits: what is there now.
    public var theirs: String? = nil
    public var conflictRevision: String? = nil
    /// The line a search asked for.
    public var line: Int? = nil

    public var id: String { path }
    public var name: String { String(path.split(separator: "/").last ?? "") }
    public var dirty: Bool { draft != nil && draft != text }
    public var conflicted: Bool { conflictRevision != nil }
    public var whole: Bool { read >= size }
    /// The web's limit: a file past it is read and not edited.
    public var editable: Bool { kind == .text && whole && size <= CodeFilesModel.editLimit }

    public init(path: String) { self.path = path }
}

public struct CodeUpload: Identifiable, Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case tooLarge, problem(CodeProblem) }
    public struct Failed: Equatable, Sendable {
        public var path: String
        public var reason: Reason
    }

    public var id: Int
    public var folder: String
    public var total: Int
    public var done = 0
    /// Of the file being sent, 0 to 1.
    public var fraction = 0.0
    public var current = ""
    public var finished = false
    /// Stopped by the user before the last file.
    public var stopped = false
    /// More files than one upload takes: none was sent.
    public var tooMany = false
    public var failed: [Failed] = []
}

/// The files of one folder: the tree, the open files with their unsaved text, search, upload and
/// download. It follows what changes on the computer while it is watched.
@MainActor
@Observable
public final class CodeFilesModel {
    public static let editLimit = 1 << 20
    public static let uploadLimit = 200 << 20
    public static let uploadFiles = 5000
    /// The largest picture the server hands over to be shown.
    public static let imageLimit = 8 << 20
    static let piece = 4 << 20

    public private(set) var entries: [String: [CodeFileEntry]] = [:]
    public private(set) var expanded: Set<String> = []
    public private(set) var loading: Set<String> = []
    public private(set) var failed: [String: CodeProblem] = [:]
    public private(set) var truncated: Set<String> = []
    public private(set) var badges: [String: String] = [:]
    public var showHidden = false
    public var showIgnored = false

    public private(set) var files: [CodeOpenFile] = []
    public var current: String?

    public private(set) var searching = false
    public private(set) var names: [String] = []
    public private(set) var matches: [CodeSearchResult.Match] = []
    public private(set) var searchTruncated = false
    public private(set) var searchProblem: CodeProblem?

    public private(set) var uploads: [CodeUpload] = []
    /// Files that are there already, waiting for the user's word.
    public private(set) var clash: [String] = []

    @ObservationIgnored private var context: PageContext
    @ObservationIgnored public let computer: String
    @ObservationIgnored public let folder: String
    @ObservationIgnored private var searchNumber = 0
    @ObservationIgnored private var uploadNumber = 0
    @ObservationIgnored private var clashAnswer: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private var clashBatch = 0
    /// The upload that runs, or waits to: the next one goes after it.
    @ObservationIgnored private var uploadTail: Task<Void, Never>?
    @ObservationIgnored private let pacing: Pacing

    public init(_ context: PageContext, computer: String, folder: String, pacing: Pacing = .real) {
        self.context = context; self.computer = computer; self.folder = folder; self.pacing = pacing
    }

    /// The sign-in it was made with is over.
    public var orphaned: Bool { context.closed }

    /// Goes on with the sign-in that holds now, so that what is typed can still be saved. The
    /// caller sees to it that the account is the same.
    public func rebind(_ context: PageContext) {
        if self.context.closed { self.context = context }
    }

    // MARK: The tree

    public func refresh() async {
        for dir in [""] + expanded.sorted() { await load(dir) }
        await readStatus()
    }

    public func load(_ dir: String) async {
        loading.insert(dir)
        defer { loading.remove(dir) }
        let client = context.client, computer = computer, folder = folder
        // Always with what git ignores, marked as such: the list leaves those out itself.
        switch await context.code({ try await client.files(computer: computer, workspace: folder, path: dir, ignored: true) }) {
        case .success(let list):
            entries[dir] = list.entries.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            if list.truncated == true { truncated.insert(dir) } else { truncated.remove(dir) }
            failed[dir] = nil
        case .failure(let problem):
            // A folder that is gone leaves the tree.
            if problem == .notFound, !dir.isEmpty { expanded.remove(dir); entries[dir] = nil }
            else { failed[dir] = problem }
        case nil: break
        }
    }

    private func readStatus() async {
        let client = context.client, computer = computer, folder = folder
        guard case .success(let status)? = await context.code({ try await client.fileStatus(computer: computer, workspace: folder) })
        else { return }
        badges = Self.badges(status.entries)
    }

    /// A file's git letter, and for every folder above it the strongest of what it holds.
    static func badges(_ entries: [CodeFileStatus.Entry]) -> [String: String] {
        let weight = ["U": 6, "D": 5, "M": 4, "R": 3, "A": 2, "?": 1]
        var out: [String: String] = [:]
        for entry in entries {
            let x = entry.x ?? "", y = entry.y ?? "", both = [x, y]
            let badge: String
            if x == "?" || y == "?" { badge = "?" }
            else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { badge = "U" }
            else if both.contains("D") { badge = "D" }
            else if both.contains("R") || both.contains("C") { badge = "R" }
            else if both.contains("A") { badge = "A" }
            else if both.contains("M") || both.contains("T") { badge = "M" }
            else { continue }
            var parts = entry.path.split(separator: "/").map(String.init)
            while !parts.isEmpty {
                let path = parts.joined(separator: "/")
                if weight[badge, default: 0] > weight[out[path] ?? "", default: 0] { out[path] = badge }
                parts.removeLast()
            }
        }
        return out
    }

    public func toggle(_ entry: CodeFileEntry) async {
        if expanded.contains(entry.path) { expanded.remove(entry.path); return }
        expanded.insert(entry.path)
        await load(entry.path)
    }

    /// The rows of the tree, top to bottom, with how deep each is.
    public var rows: [(entry: CodeFileEntry, depth: Int)] {
        var out: [(CodeFileEntry, Int)] = []
        func add(_ dir: String, _ depth: Int) {
            for entry in entries[dir] ?? [] {
                if !showHidden, entry.hidden == true || entry.name.hasPrefix(".") { continue }
                if !showIgnored, entry.ignored == true { continue }
                out.append((entry, depth))
                if entry.isDirectory, expanded.contains(entry.path), depth < 30 { add(entry.path, depth + 1) }
            }
        }
        add("", 0)
        return out
    }

    // MARK: Open files

    public var currentFile: CodeOpenFile? { files.first { $0.path == current } }
    public var unsaved: Bool { files.contains(where: \.dirty) }

    private func index(_ path: String) -> Int? { files.firstIndex { $0.path == path } }

    private func edit(_ path: String, _ change: (inout CodeOpenFile) -> Void) {
        if let i = index(path) { change(&files[i]) }
    }

    public func open(_ path: String, line: Int? = nil) async {
        current = path
        if index(path) != nil { edit(path) { $0.line = line }; return }
        var file = CodeOpenFile(path: path)
        file.line = line
        files.append(file)
        await read(path)
    }

    /// Unsaved text goes with it: the screen asks first.
    public func close(_ path: String) {
        guard let i = index(path) else { return }
        files.remove(at: i)
        if current == path { current = files.indices.contains(i) ? files[i].path : files.last?.path }
    }

    private func content(_ path: String, offset: Int) async -> Result<CodeFileContent, CodeProblem>? {
        let client = context.client, computer = computer, folder = folder
        return await context.code { try await client.fileContent(computer: computer, workspace: folder, path: path, offset: offset) }
    }

    /// Reads the file again. What is typed and not saved stays: where the file is another one now,
    /// the user is told.
    public func read(_ path: String) async { await read(path, dropDraft: false) }

    private func read(_ path: String, dropDraft: Bool) async {
        let found = await content(path, offset: 0)
        var picture: Data?
        if case .success(let got) = found, got.kind == "image", (got.size ?? 0) <= Self.imageLimit {
            if let inline = got.content {
                picture = Data(base64Encoded: inline)
            } else {
                let client = context.client, computer = computer, folder = folder
                if case .success(let data)? = await context.code({
                    try await client.workspaceImage(computer: computer, workspace: folder, path: path)
                }) { picture = data }
            }
        }
        // Asked now, not before: it may have been typed while this was on its way.
        let dirty = files.first { $0.path == path }?.dirty == true
        switch found {
        case .success(let got):
            edit(path) { file in
                if dirty && !dropDraft {
                    guard got.revision != file.revision else { return }
                    file.conflictRevision = got.revision
                    file.theirs = got.kind == "text" ? Self.decoded(got) : nil
                    return
                }
                file.revision = got.revision
                file.size = got.size ?? 0
                file.read = got.length ?? file.size
                file.draft = nil
                file.conflictRevision = nil
                file.theirs = nil
                file.problem = nil
                file.image = nil
                switch got.kind {
                case "text":
                    file.kind = .text
                    file.text = Self.decoded(got)
                case "image" where file.size <= Self.imageLimit:
                    file.kind = .image
                    file.image = picture
                    file.read = file.size
                default: file.kind = .other
                }
            }
        case .failure(let problem):
            edit(path) { file in
                // Typed words are not put away behind a failure.
                guard dirty else { file.kind = .failed(problem); return }
                // Deleted there: saving again makes it anew.
                if problem == .notFound { file.revision = nil; file.conflictRevision = nil }
                file.problem = problem
            }
        case nil: break
        }
    }

    static func decoded(_ content: CodeFileContent) -> String {
        guard let text = content.content else { return "" }
        if content.encoding == "base64" {
            return Data(base64Encoded: text).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        return text
    }

    /// The next part of a file past the first megabyte.
    public func readMore(_ path: String) async {
        guard let file = files.first(where: { $0.path == path }), !file.whole, file.kind == .text else { return }
        guard case .success(let got)? = await content(path, offset: file.read) else { return }
        // A file that changed meanwhile is read from the start.
        guard got.revision == file.revision else { return await read(path) }
        edit(path) {
            $0.text += Self.decoded(got)
            $0.read += got.length ?? 0
        }
    }

    public func type(_ path: String, _ text: String) {
        edit(path) { $0.draft = text == $0.text ? nil : text; $0.problem = nil }
    }

    public func discard(_ path: String) {
        edit(path) { $0.draft = nil }
        if files.first(where: { $0.path == path })?.conflicted == true { Task { await read(path) } }
    }

    /// Saves every unsaved file, as before quitting. False when something is still unsaved: it
    /// could not be written, or the file changed on the computer.
    public func saveAll() async -> Bool {
        while files.contains(where: \.saving), !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        for path in files.filter(\.dirty).map(\.path) { await save(path) }
        return !unsaved
    }

    public func discardAll() {
        for i in files.indices { files[i].draft = nil }
    }

    /// Writes the draft over the revision that was read, or with `overwrite` over the one that is
    /// there now, which the user has been shown.
    public func save(_ path: String, overwrite: Bool = false) async {
        guard let file = files.first(where: { $0.path == path }), let draft = file.draft, !file.saving,
              file.editable else { return }
        // A file that changed is saved over only on the user's word.
        if file.conflicted && !overwrite { return }
        let base = overwrite ? file.conflictRevision ?? file.revision : file.revision
        edit(path) { $0.saving = true; $0.problem = nil }
        let client = context.client, computer = computer, folder = folder
        let saved = await context.code {
            try await client.saveFile(computer: computer, workspace: folder, path: path, content: draft, baseRevision: base)
        }
        edit(path) { $0.saving = false }
        switch saved {
        case .success(let entry):
            edit(path) { file in
                file.text = draft
                // What was typed while it was saved stays unsaved.
                if file.draft == draft { file.draft = nil }
                file.revision = entry.revision
                file.size = draft.utf8.count
                file.read = file.size
                file.conflictRevision = nil
                file.theirs = nil
            }
        case .failure(.fileChanged): await conflict(path)
        case .failure(.unsure):
            // It may be written: what is there says.
            if case .success(let got)? = await content(path, offset: 0), Self.decoded(got) == draft {
                edit(path) { $0.text = draft; $0.draft = nil; $0.revision = got.revision }
            } else {
                edit(path) { $0.problem = .unsure }
            }
        case .failure(let problem): edit(path) { $0.problem = problem }
        case nil: break
        }
    }

    private func conflict(_ path: String) async {
        switch await content(path, offset: 0) {
        case .success(let got):
            edit(path) {
                $0.conflictRevision = got.revision
                $0.theirs = got.kind == "text" ? Self.decoded(got) : nil
            }
        case .failure(.notFound):
            // Deleted there: saving again makes it anew.
            edit(path) { $0.revision = nil; $0.conflictRevision = nil; $0.problem = .notFound }
        case .failure(let problem): edit(path) { $0.problem = problem }
        case nil: break
        }
    }

    /// Theirs replaces mine.
    public func takeTheirs(_ path: String) async { await read(path, dropDraft: true) }

    // MARK: Changes on the computer

    /// Follows the folders shown until the task is cancelled.
    public func watch() async {
        let transport = StreamTransport(trust: context.client.session.trust)
        defer { transport.invalidate() }
        var wait: TimeInterval = 2
        while !Task.isCancelled, !context.closed {
            let watched = Array(([""] + expanded.sorted()).prefix(64))
            let call = CereaClient.Call(path: ["workspaces", "files", "events"],
                                        query: [("computerId", computer), ("workspaceId", folder)]
                                            + watched.map { ("path", $0.isEmpty ? "." : $0) })
            let connection = EventConnection(client: context.client, transport: transport, pacing: pacing)
            let (stream, news) = AsyncStream<Change>.makeStream()
            let reader = Task {
                let end = await connection.run(call, lastEventID: nil) { event in
                    switch event.event {
                    case "ready": news.yield(.all)
                    case "changed":
                        struct Changed: Decodable { var paths: [String]?; var overflow: Bool? }
                        let found = try? decodeJSON(Changed.self, from: Data(event.data.utf8))
                        news.yield(found?.overflow == true ? .all : .paths(found?.paths ?? []))
                    default: break
                    }
                    return true
                }
                news.finish()
                return end
            }
            await withTaskCancellationHandler {
                for await change in stream {
                    wait = 2
                    await changed(change)
                    // Another set of folders is shown: watch those.
                    if Array(([""] + expanded.sorted()).prefix(64)) != watched { break }
                }
            } onCancel: { reader.cancel() }
            reader.cancel()
            let end = await reader.value
            // Only what trying again cannot change ends it; a computer that is offline comes back.
            if case .refused(let error) = end, Self.watchIsOver(error) { return }
            if Array(([""] + expanded.sorted()).prefix(64)) != watched { continue }
            do { try await pacing.sleep(wait) } catch { return }
            wait = min(wait * 2, 60)
        }
    }

    static func watchIsOver(_ error: any Error) -> Bool {
        if error is SignInError { return true }
        // Gone, switched off, or a sign-in the server no longer takes.
        if [401, 404].contains((error as? APIError)?.status ?? 0) { return true }
        switch CodeProblem.of(error) {
        case .signIn, .notSupported, .notFound: return true
        default: return false
        }
    }

    enum Change: Sendable { case all, paths([String]) }

    func changed(_ change: Change) async {
        var dirs: Set<String> = []
        var touched: [String] = []
        switch change {
        case .all:
            dirs = Set([""] + expanded)
            touched = files.map(\.path)
        case .paths(let paths):
            for path in paths {
                let dir = path.split(separator: "/").dropLast().joined(separator: "/")
                dirs.insert(dir)
                if entries[path] != nil { dirs.insert(path) }
                touched.append(path)
            }
        }
        for dir in dirs.sorted() where entries[dir] != nil { await load(dir) }
        await readStatus()
        for path in Set(touched) { await look(path) }
    }

    /// An open file that changed is read anew; with unsaved edits the user is told instead.
    private func look(_ path: String) async {
        guard let file = files.first(where: { $0.path == path }), !file.saving, file.kind != .loading else { return }
        let client = context.client, computer = computer, folder = folder
        guard case .success(let entry)? = await context.code({
            try await client.fileDetail(computer: computer, workspace: folder, path: path)
        }), entry.revision != nil, entry.revision != file.revision else { return }
        guard let now = files.first(where: { $0.path == path }), now.revision == file.revision, !now.saving else { return }
        if now.dirty { await conflict(path) } else { await read(path) }
    }

    // MARK: Search

    public func search(_ words: String, inNames: Bool, glob: String = "", regex: Bool = false, caseSensitive: Bool = false) async {
        searchNumber += 1
        let number = searchNumber
        searchProblem = nil
        guard !words.isEmpty else { names = []; matches = []; searching = false; searchTruncated = false; return }
        searching = true
        let client = context.client, computer = computer, folder = folder
        let found = await context.code {
            try await client.searchFiles(computer: computer, workspace: folder, names: inNames, query: words, glob: glob,
                                         regex: regex, caseSensitive: caseSensitive)
        }
        guard number == searchNumber else { return }
        searching = false
        switch found {
        case .success(let result):
            names = result.paths ?? []
            matches = result.matches ?? []
            searchTruncated = result.truncated == true
        case .failure(let problem): names = []; matches = []; searchProblem = problem
        case nil: break
        }
    }

    // MARK: Upload

    /// A file of this Mac and where it goes below the folder it is dropped on.
    public struct Source: Sendable {
        public var file: URL
        public var path: String
        public var size: Int
        public init(file: URL, path: String, size: Int) { self.file = file; self.path = path; self.size = size }
    }

    /// The files at these places, those of folders with their path below it.
    public nonisolated static func sources(_ urls: [URL], limit: Int = CodeFilesModel.uploadFiles) -> [Source] {
        var out: [Source] = []
        let manager = FileManager.default
        func add(_ url: URL, _ path: String) {
            guard out.count <= limit, let attributes = try? manager.attributesOfItem(atPath: url.path),
                  let type = attributes[.type] as? FileAttributeType else { return }
            // A link is not followed: it could lead anywhere.
            if type == .typeRegular {
                out.append(Source(file: url, path: path, size: attributes[.size] as? Int ?? 0))
            } else if type == .typeDirectory {
                for name in (try? manager.contentsOfDirectory(atPath: url.path))?.sorted() ?? [] {
                    add(url.appendingPathComponent(name), path + "/" + name)
                }
            }
        }
        for url in urls { add(url, url.lastPathComponent) }
        return out
    }

    /// One upload after another, so that only one asks about a file that is there.
    public func upload(_ urls: [URL], into directory: String) async {
        let sources = await Task.detached { CodeFilesModel.sources(urls) }.value
        guard !sources.isEmpty else { return }
        uploadNumber += 1
        let id = uploadNumber
        var batch = CodeUpload(id: id, folder: directory, total: sources.count)
        if sources.count > Self.uploadFiles {
            batch.finished = true
            batch.tooMany = true
            uploads.append(batch)
            return
        }
        uploads.append(batch)
        let previous = uploadTail
        let mine = Task {
            await previous?.value
            await self.run(id, sources, into: directory)
        }
        uploadTail = mine
        await mine.value
    }

    private func stopped(_ id: Int) -> Bool { uploads.first { $0.id == id }?.stopped != false }

    /// Stops an upload that runs or waits. What was sent whole stays on the computer.
    public func cancelUpload(_ id: Int) {
        update(id) { if !$0.finished { $0.stopped = true } }
        if !clash.isEmpty, clashBatch == id { answerClash(nil) }
    }

    private func run(_ id: Int, _ sources: [Source], into directory: String) async {
        /// Nil until asked: then whether to replace what is there.
        var replace: Bool?
        for source in sources {
            if stopped(id) || context.closed { break }
            update(id) { $0.current = source.path; $0.fraction = 0 }
            if source.size > Self.uploadLimit {
                update(id) { $0.failed.append(.init(path: source.path, reason: .tooLarge)); $0.done += 1 }
                continue
            }
            var result = await send(source, into: directory, id: id, overwrite: replace == true)
            if result == .fileChanged, replace == nil, !stopped(id) {
                clash = [source.path]
                clashBatch = id
                replace = await withCheckedContinuation { clashAnswer = $0 }
                clash = []
                if replace == nil { update(id) { $0.stopped = true }; break }
                if replace == true { result = await send(source, into: directory, id: id, overwrite: true) }
            }
            // Stopped in the middle of this file: it is neither sent nor failed.
            if result != nil, stopped(id) { break }
            update(id) {
                $0.done += 1
                if let result, !(result == .fileChanged && replace == false) {
                    $0.failed.append(.init(path: source.path, reason: .problem(result)))
                }
            }
        }
        update(id) { $0.finished = true }
        if entries[directory] != nil || directory.isEmpty { await load(directory) }
        await readStatus()
    }

    /// Replace (true), skip (false) or stop (nil), for this and every later clash of the batch.
    public func answerClash(_ replace: Bool?) {
        let waiting = clashAnswer
        clashAnswer = nil
        waiting?.resume(returning: replace)
    }

    public func dismissUpload(_ id: Int) { uploads.removeAll { $0.id == id && $0.finished } }

    private func update(_ id: Int, _ change: (inout CodeUpload) -> Void) {
        if let i = uploads.firstIndex(where: { $0.id == id }) { change(&uploads[i]) }
    }

    private struct Stopped: Error {}

    /// Nil when it is there.
    private func send(_ source: Source, into directory: String, id: Int, overwrite: Bool) async -> CodeProblem? {
        let client = context.client, computer = computer, folder = folder
        let started = await context.code {
            try await client.startFileUpload(computer: computer, workspace: folder, directory: directory,
                                             path: source.path, size: source.size, overwrite: overwrite)
        }
        let upload: String
        switch started {
        case .success(let found): upload = found
        case .failure(let problem): return problem
        case nil: return .other
        }
        let sent: Result<Void, CodeProblem>? = await context.code {
            let handle = try FileHandle(forReadingFrom: source.file)
            defer { try? handle.close() }
            var offset = 0
            while offset < source.size {
                if await self.stopped(id) { throw Stopped() }
                let bytes = try handle.read(upToCount: Self.piece) ?? Data()
                // Shorter than it was: it changed on this Mac.
                if bytes.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                try await client.sendFilePiece(computer: computer, workspace: folder, upload: upload, offset: offset, bytes: bytes)
                offset += bytes.count
                let fraction = Double(offset) / Double(source.size)
                await MainActor.run { self.update(id) { $0.fraction = fraction } }
            }
            try await client.finishFileUpload(computer: computer, workspace: folder, upload: upload)
        }
        switch sent {
        case .success: return nil
        case .failure(let problem):
            // Repeating a finish commits once.
            if problem == .unsure, case .success? = await context.code({
                try await client.finishFileUpload(computer: computer, workspace: folder, upload: upload)
            }) { return nil }
            _ = await context.code { try await client.dropFileUpload(computer: computer, workspace: folder, upload: upload) }
            return problem
        case nil: return .other
        }
    }

    // MARK: Download

    /// Nil when it is there.
    public func download(_ entry: CodeFileEntry, to destination: URL) async -> CodeProblem? {
        let client = context.client, computer = computer, folder = folder, mark = context.marking
        switch await context.code({
            try await client.downloadWorkspaceFile(computer: computer, workspace: folder, path: entry.path,
                                                   zip: entry.isDirectory, to: destination, mark: mark)
        }) {
        case .success: return nil
        case .failure(let problem): return problem
        case nil: return .other
        }
    }
}
#endif
