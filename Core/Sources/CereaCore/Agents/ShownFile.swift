// A file a coding agent showed, opened: the copy the server keeps of it (or the file on the computer
// while there is none), its versions, a page with the files it names, an edit written back, and a
// public link. The web's presented files (ADR 0150).
#if os(macOS) || os(Linux)
import Foundation
import Observation

extension CereaClient {
    struct AgentCopyAnswer: Decodable, Sendable {
        var copied: Bool
        var reason: String?
        var artifact: CodeAgentArtifact?
    }

    struct AgentEditAnswer: Decodable, Sendable {
        var saved: Bool
        var artifact: CodeAgentArtifact?
        var revision: String?
    }

    /// Has the server keep a copy of a file a session showed; `sources`: what a page loaded.
    func copyAgentArtifact(_ ref: AgentRef, workspace: String, path: String, callID: String,
                           sources: [String]) async throws -> AgentCopyAnswer {
        var body: [String: JSONValue] = ["computerId": .string(ref.computer), "workspaceId": .string(workspace),
                                         "sessionId": .string(ref.agent), "path": .string(path),
                                         "callId": .string(callID)]
        if !sources.isEmpty { body["sources"] = .array(sources.prefix(200).map(JSONValue.string)) }
        return try await decode(Call(method: "POST", path: ["agents", "artifacts"], body: try Self.json(body),
                                     timeout: 300))
    }

    /// The bytes of one version, or of a file kept with its page.
    func agentArtifactData(id: String, version: String, file: String?) async throws -> Data {
        try await perform(Call(path: ["agents", "artifacts", id, "versions", version, "content"],
                               query: [("file", file)], timeout: 300)).0
    }

    func editAgentArtifact(id: String, base: String, content: String, session: String) async throws -> AgentEditAnswer {
        try await decode(Call(method: "POST", path: ["agents", "artifacts", id, "versions"],
                              body: try Self.json(["baseVersionId": .string(base), "content": .string(content),
                                                   "editSession": .string(session)]), timeout: 300))
    }
}

@MainActor
@Observable
public final class ShownFileModel {
    /// Why what is on the screen is not simply the newest copy of what was shown.
    public enum Note: Equatable, Sendable {
        /// The server keeps no copy: the file stays on the computer.
        case notKept(String)
        /// The computer can't be asked: this is an earlier copy.
        case earlierCopy
        case tooLarge
    }

    public private(set) var phase = CodePhase.loading
    public private(set) var copy: CodeAgentArtifact?
    public private(set) var note: Note?
    /// Nil: the newest.
    public private(set) var chosen: String?
    /// The bytes on the screen; nil while they are read, or when they are too large to show.
    public private(set) var data: Data?
    /// A page with the files it names put into it.
    public private(set) var page: PageBundler.Result?

    /// What is being typed; nil while nothing is edited.
    public var draft: String?
    public private(set) var saving = false
    public private(set) var saveProblem: CodeProblem?
    /// The computer has the edit, but the server could not keep it.
    public private(set) var savedUnrecorded = false

    @ObservationIgnored private var context: PageContext
    @ObservationIgnored public let ref: AgentRef
    @ObservationIgnored public let workspace: String
    @ObservationIgnored public let file: PresentedFile
    @ObservationIgnored private var editSession = UUID().uuidString
    @ObservationIgnored private var editBase: String?
    @ObservationIgnored private var reading = 0

    /// The largest file read into the app to be looked at.
    public static let previewLimit = 8 << 20

    public init(_ context: PageContext, ref: AgentRef, workspace: String, file: PresentedFile) {
        self.context = context
        self.ref = ref
        self.workspace = workspace
        self.file = file
    }

    /// The same account signed in again: the draft stays, and is saved with the new sign-in.
    public func rebind(_ context: PageContext) { self.context = context }

    /// False where the server makes no public links.
    public private(set) var linksOn = true

    /// Oldest first, as the server lists them.
    public var versions: [CodeAgentArtifact.Version] { copy?.versions ?? [] }
    public var version: CodeAgentArtifact.Version? {
        chosen.flatMap { id in versions.first { $0.id == id } } ?? versions.last
    }
    public var isLatest: Bool { chosen == nil || chosen == versions.last?.id }

    public var text: String? {
        guard file.isText, let data, data.count <= PresentedFile.textLimit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The bytes are here and can't be shown: a text kind that is too large to read as text, or is
    /// not text at all.
    public var unshowable: Bool { phase == .ready && file.isText && data != nil && text == nil }

    /// Markdown and tables are what is edited by hand, as on the web: the newest copy, its text
    /// whole, and a computer that takes writes.
    public func canEdit(writable: Bool) -> Bool {
        guard writable, isLatest, version != nil, file.kind == "markdown" || file.kind == "csv",
              let text else { return false }
        return !Self.mixedLineEndings(text)
    }

    public var dirty: Bool { draft != nil && draft != text }

    static func mixedLineEndings(_ text: String) -> Bool {
        var crlf = false, bare = false, previous: Unicode.Scalar = " "
        for scalar in text.unicodeScalars {
            if scalar == "\n" { if previous == "\r" { crlf = true } else { bare = true } }
            if previous == "\r", scalar != "\n" { return true }
            previous = scalar
        }
        return previous == "\r" || (crlf && bare)
    }

    // MARK: - Reading

    /// Reads what the server keeps, has it keep what was shown if it does not yet, and reads that.
    public func load() async {
        note = nil
        if data == nil { phase = .loading }
        var failed: CodeProblem?
        switch await list() {
        case .success(let found): copy = found
        case .failure(let problem): failed = problem
        case nil: return
        }
        var live = false
        if copy?.versions.contains(where: { ($0.callIds ?? []).contains(file.callID) || $0.callId == file.callID }) != true {
            switch await keep() {
            case .success(let answer):
                if let found = answer.artifact { copy = found }
                if !answer.copied {
                    note = .notKept(answer.reason ?? "unavailable")
                    live = true
                }
            case .failure(let problem):
                failed = problem
                if copy?.versions.isEmpty == false { note = .earlierCopy } else { live = true }
            case nil: return
            }
        }
        await read(live: live, failed: failed)
        if copy != nil {
            let client = context.client
            if case .success(let links)? = await context.code({ try await client.sharedLinks() }) {
                linksOn = links.enabled != false
            }
        }
    }

    private func list() async -> Result<CodeAgentArtifact?, CodeProblem>? {
        let client = context.client, ref = ref, path = file.path
        return await context.code {
            var cursor: String?
            for _ in 0..<20 {
                let found = try await client.agentArtifacts(ref, cursor: cursor)
                if let match = found.items.first(where: { $0.path == path }) { return match }
                cursor = found.nextCursor
                if cursor == nil { break }
            }
            return nil
        }
    }

    private func keep() async -> Result<CereaClient.AgentCopyAnswer, CodeProblem>? {
        var sources: [String] = []
        if file.isPage, file.size <= PresentedFile.textLimit,
           case .success(let bytes)? = await context.code({ [reader = computerReader(), path = file.path] in
               try await reader(path, PresentedFile.textLimit)
           }) {
            sources = await PageBundler.bundle(String(decoding: bytes, as: UTF8.self), path: file.path,
                                               read: computerReader()).sources
        }
        let client = context.client, ref = ref, workspace = workspace, file = file
        return await context.code { [sources] in
            try await client.copyAgentArtifact(ref, workspace: workspace, path: file.path, callID: file.callID,
                                               sources: sources)
        }
    }

    /// A file as it is on the computer now, in the pieces the computer hands over.
    private nonisolated static func live(_ client: CereaClient, _ computer: String, _ workspace: String,
                                         _ path: String, room: Int) async throws -> Data {
        var out = Data(), revision: String?
        repeat {
            let piece = try await client.fileContent(computer: computer, workspace: workspace, path: path,
                                                     offset: out.count)
            guard (piece.size ?? 0) <= room else { throw PageBundler.ReadProblem.tooLarge }
            if let revision, revision != piece.revision { throw APIError(status: 409, code: Open(raw: "file_changed")) }
            revision = piece.revision
            // What is not handed over in pieces (most binary files) is downloaded whole.
            guard let content = piece.content,
                  let bytes = piece.encoding == "base64" ? Data(base64Encoded: content) : Data(content.utf8) else {
                return try await downloaded(client, computer, workspace, path, room: room)
            }
            out.append(bytes)
            if piece.eof != false { return out }
            if bytes.isEmpty { throw APIError.unreadable(status: 200) }
        } while out.count <= room
        throw PageBundler.ReadProblem.tooLarge
    }

    private nonisolated static func downloaded(_ client: CereaClient, _ computer: String, _ workspace: String,
                                               _ path: String, room: Int) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cerea-shown-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await client.downloadWorkspaceFile(computer: computer, workspace: workspace, path: path, zip: false, to: file)
        let data = try Data(contentsOf: file)
        guard data.count <= room else { throw PageBundler.ReadProblem.tooLarge }
        return data
    }

    private func computerReader() -> PageBundler.Reader {
        let client = context.client, computer = ref.computer, workspace = workspace
        return { path, room in try await Self.live(client, computer, workspace, path, room: room) }
    }

    private func read(live: Bool, failed: CodeProblem?) async {
        reading += 1
        let mine = reading
        let client = context.client, path = file.path
        let id = copy?.id, shown = version
        let size: Int? = live ? file.size : shown?.size
        if let size, size > Self.previewLimit {
            data = nil
            page = nil
            note = .tooLarge
            phase = .ready
            return
        }
        let reader = computerReader()
        let outcome: Result<Data, CodeProblem>?
        if !live, let id, let shown {
            outcome = await context.code { try await client.agentArtifactData(id: id, version: shown.id, file: nil) }
        } else {
            outcome = await context.code {
                do { return try await reader(path, Self.previewLimit) }
                catch PageBundler.ReadProblem.tooLarge { throw APIError(status: 413, code: Open(.file_too_large)) }
            }
        }
        guard mine == reading else { return }
        switch outcome {
        case .success(let bytes):
            data = bytes
            phase = .ready
        case .failure(let problem):
            phase = .failed(failed ?? problem)
            return
        case nil: return
        }
        guard file.isPage, let data, data.count <= PresentedFile.textLimit else { page = nil; return }
        var from = reader
        // The files kept with the copy are the ones it was seen with; the computer's may have moved on.
        if !live, let id, let shown, let kept = shown.files, !kept.isEmpty {
            let paths = Set(kept.map(\.path))
            from = { path, room in
                guard paths.contains(path) else { throw APIError(status: 404, code: Open(.not_found)) }
                let bytes = try await client.agentArtifactData(id: id, version: shown.id, file: path)
                guard bytes.count <= room else { throw PageBundler.ReadProblem.tooLarge }
                return bytes
            }
        }
        let bundled = await PageBundler.bundle(String(decoding: data, as: UTF8.self), path: path, read: from)
        if mine == reading { page = bundled }
    }

    public func choose(_ id: String?) async {
        let id = id == versions.last?.id ? nil : id
        guard id != chosen, draft == nil else { return }
        chosen = id
        data = nil
        page = nil
        await read(live: false, failed: nil)
    }

    /// The version on the screen, written to `url`.
    public func save(to url: URL) async -> CodeProblem? {
        let client = context.client, mark = context.marking
        let id = copy?.id, shown = version, computer = ref.computer, workspace = workspace, path = file.path
        switch await context.code({
            if let id, let shown {
                try await client.downloadAgentArtifact(id: id, version: shown.id, to: url, mark: mark)
            } else {
                try await client.downloadWorkspaceFile(computer: computer, workspace: workspace, path: path,
                                                       zip: false, to: url, mark: mark)
            }
        }) {
        case .failure(let failed): return failed
        default: return nil
        }
    }

    // MARK: - Editing

    public func edit(writable: Bool) {
        guard canEdit(writable: writable), draft == nil else { return }
        draft = text
        editBase = version?.id
        editSession = UUID().uuidString
        saveProblem = nil
        savedUnrecorded = false
    }

    public func discard() {
        draft = nil
        editBase = nil
        saveProblem = nil
    }

    /// Writes the draft back to the computer. A file that moved on there is not overwritten, and
    /// the draft stays.
    @discardableResult
    public func saveDraft() async -> Bool {
        guard !saving, let draft, let id = copy?.id, let base = editBase else { return false }
        if draft == text { discard(); return true }
        saving = true
        defer { saving = false }
        saveProblem = nil
        let client = context.client, session = editSession
        switch await context.code({
            try await client.editAgentArtifact(id: id, base: base, content: draft, session: session)
        }) {
        case .success(let answer):
            if let found = answer.artifact {
                copy = found
                editBase = found.versions.last?.id
            }
            savedUnrecorded = answer.saved && answer.artifact == nil
            data = Data(draft.utf8)
            chosen = nil
            // What was typed while it was on its way stays a draft.
            if self.draft == draft { discard() }
            return true
        case .failure(let failed):
            saveProblem = failed
            return false
        case nil:
            return false
        }
    }

    // MARK: - Sharing

    /// Only what the server holds a copy of can be shared.
    public var canShare: Bool { linksOn && copy != nil && version != nil && draft == nil }
}
#endif
