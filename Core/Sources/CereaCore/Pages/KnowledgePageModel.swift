#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Knowledge: the knowledge bases and, of the one that is open, its documents and who
/// reads it.
@MainActor
@Observable
public final class KnowledgePageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var bases: [KnowledgeBase] = []
    public private(set) var status: KnowledgeStatus?
    public private(set) var readers: [DocumentReader] = []
    public private(set) var groups: [BillingAccount] = []

    /// Of the open base.
    public private(set) var openID: String?
    public private(set) var documents: [KnowledgeDocument] = []
    public private(set) var documentsPhase = ListPhase.loading
    public private(set) var shares: [KnowledgeShare] = []
    public private(set) var uploads: ResourceUploadQueue?
    /// Notes typed and not yet added, by base.
    public private(set) var noteDrafts: [String: String] = [:]
    /// What the last action was refused with.
    public private(set) var problem: LiveProblem?
    public private(set) var busy = false
    /// The text read from one document, shown over the list.
    public private(set) var text: KnowledgeText?
    /// Raised when something starts to be prepared, so the list is followed again.
    public private(set) var work = 0

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private let pacing: Pacing
    /// One for each base files were added to, so that opening another stops none.
    @ObservationIgnored private var queues: [String: ResourceUploadQueue] = [:]

    public init(_ context: PageContext, pacing: Pacing = .real) {
        self.context = context; self.pacing = pacing
    }

    public var open: KnowledgeBase? { bases.first { $0.id == openID } }
    /// Those the user made or was given, apart from the past chats of projects.
    public var own: [KnowledgeBase] { bases.filter { $0.project == nil } }
    public var ofProjects: [KnowledgeBase] { bases.filter { $0.project != nil } }
    public var preparing: Bool { documents.contains { $0.preparing } }

    public func load() async {
        if case .failed = phase { phase = .loading }
        let client = context.client, context = context
        guard let answer = await context.attempt({ try await context.all { try await client.knowledgeBases(cursor: $0) } }) else { return }
        switch answer {
        case .success(let found): bases = found; phase = .loaded
        case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
        }
        if case .success(let found)? = await context.attempt({ try await client.knowledgeStatus() }) {
            status = found
            for queue in queues.values { queue.limit = found.maxDocumentBytes }
        }
        if case .success(let found)? = await context.attempt({ try await context.all { try await client.documentReaders(cursor: $0) } }) {
            readers = found
        }
    }

    // MARK: One base

    public func show(_ id: String?) {
        guard id != openID else { return }
        openID = id
        documents = []
        shares = []
        documentsPhase = .loading
        problem = nil
        text = nil
        uploads = id.map(queue)
    }

    private func queue(for id: String) -> ResourceUploadQueue {
        if let found = queues[id] { return found }
        let client = context.client
        let queue = ResourceUploadQueue(context, pacing: pacing, take: { upload, _ in
            _ = try await client.addKnowledgeDocument(id, upload: upload)
        }, added: { [weak self] in await self?.added(to: id) })
        queue.limit = status?.maxDocumentBytes ?? context.limits?.maxDocumentBytes
        queues[id] = queue
        return queue
    }

    private func added(to id: String) async {
        if openID == id {
            await readDocuments()
            if openID == id { work += 1 }
        } else if case .success(let found)? = await context.attempt({ [client = context.client] in try await client.knowledgeBase(id) }),
                  let i = bases.firstIndex(where: { $0.id == id }) {
            bases[i] = found
        }
    }

    /// The documents of the open base, and the base's counts.
    public func readDocuments() async {
        guard let id = openID else { return }
        let client = context.client, context = context
        guard let answer = await context.attempt({ try await context.all { try await client.knowledgeDocuments(id, cursor: $0) } }),
              openID == id else { return }
        switch answer {
        case .success(let found): documents = found; documentsPhase = .loaded
        case .failure(let problem): if documentsPhase != .loaded { documentsPhase = .failed(problem) }
        }
        if case .success(let found)? = await context.attempt({ try await client.knowledgeBase(id) }),
           let i = bases.firstIndex(where: { $0.id == id }) {
            bases[i] = found
        }
    }

    /// Reads the documents now, and again while any is being prepared: after 2 seconds, then less
    /// and less often. Ends with its task.
    public func follow() async {
        await readDocuments()
        var delay: TimeInterval = 2
        while !Task.isCancelled, !context.closed, preparing {
            do { try await pacing.sleep(delay) } catch { return }
            await readDocuments()
            delay = min(delay * 1.5, 15)
        }
    }

    /// Runs one action on the open base. True when it was done.
    @discardableResult
    private func act(_ action: @escaping @Sendable (CereaClient) async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        problem = nil
        let client = context.client
        guard let answer = await context.attempt({ try await action(client) }) else { return false }
        if case .failure(let refused) = answer {
            problem = refused
            return false
        }
        await readDocuments()
        work += 1
        return true
    }

    /// For a `ResourceForm`: makes a base and opens it.
    public func create(_ draft: KnowledgeBaseDraft) async throws -> KnowledgeBaseDraft {
        let made = try await context.client.createKnowledgeBase(draft)
        bases.insert(made, at: 0)
        phase = .loaded
        show(made.id)
        return KnowledgeBaseDraft()
    }

    public func delete() async -> Bool {
        guard let id = openID else { return false }
        let done = await act { try await $0.deleteKnowledgeBase(id) }
        if done || problem == .gone {
            queues.removeValue(forKey: id)?.stop()
            noteDrafts[id] = nil
            show(nil)
            bases.removeAll { $0.id == id }
            return true
        }
        return false
    }

    public func setReader(_ reader: String?) async {
        guard let id = openID else { return }
        await act { _ = try await $0.setKnowledgeReader(id, reader) }
    }

    /// Nil: with the model it has. Empty: with the server's default.
    public func reindex(model: String?) async {
        guard let id = openID else { return }
        await act { _ = try await $0.reindexKnowledgeBase(id, model: model) }
    }

    /// The note being typed for the open base.
    public var noteDraft: String {
        get { openID.flatMap { noteDrafts[$0] } ?? "" }
        set { if let openID { noteDrafts[openID] = newValue } }
    }

    /// Adds what is typed. It stays when it can't be added.
    @discardableResult
    public func addNote() async -> Bool {
        guard let id = openID else { return false }
        return await addNote(to: id)
    }

    /// A note as text: its first line names it.
    private func addNote(to id: String) async -> Bool {
        let typed = noteDrafts[id] ?? ""
        let note = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return false }
        let title = String((note.split(whereSeparator: \.isNewline).first ?? "").prefix(80))
        let done = await act { _ = try await $0.addKnowledgeNote(id, text: note, title: title) }
        if done, noteDrafts[id] == typed { noteDrafts[id] = nil }
        return done
    }

    /// What goes into a base that was just made.
    public func fill(_ id: String, files: [URL], note: String) async {
        queue(for: id).add(files)
        guard !note.allSatisfy(\.isWhitespace) else { return }
        noteDrafts[id] = note
        _ = await addNote(to: id)
    }

    public func remove(document: String) async {
        guard let id = openID else { return }
        await act { try await $0.deleteKnowledgeDocument(id, document) }
    }

    public func retry(document: String) async {
        guard let id = openID else { return }
        await act { _ = try await $0.retryKnowledgeDocument(id, document) }
    }

    public func reread(document: String, reader: String?) async {
        guard let id = openID else { return }
        await act { _ = try await $0.rereadKnowledgeDocument(id, document, reader: reader) }
    }

    // MARK: Reading a document

    public func readText(_ document: String) async {
        guard let id = openID else { return }
        problem = nil
        let answer = await context.attempt { try await context.client.knowledgeText(id, document) }
        guard openID == id else { return }
        switch answer {
        case .success(let found): text = found
        case .failure(let refused): problem = refused
        case nil: break
        }
    }

    public func closeText() { text = nil }

    /// Downloads the original, ready to be opened.
    public func file(of document: KnowledgeDocument) async -> URL? {
        guard let id = openID else { return nil }
        problem = nil
        let client = context.client, documentID = document.id
        let answer = await context.opened(document.filename ?? document.title, in: "knowledge-" + documentID) {
            try await client.downloadKnowledgeDocument(id, documentID, to: $0)
        }
        switch answer {
        case .success(let url): return url
        case .failure(let refused): problem = refused
        case nil: break
        }
        return nil
    }

    // MARK: Sharing

    public func readShares() async {
        guard let id = openID, open?.owned == true else { return }
        let client = context.client, context = context
        let answer = await context.attempt { try await context.all { try await client.knowledgeShares(id, cursor: $0) } }
        guard openID == id else { return }
        if case .success(let found)? = answer { shares = found }
        if groups.isEmpty,
           case .success(let found)? = await context.attempt({ try await context.all { try await client.billingAccounts(cursor: $0) } }) {
            groups = found
        }
    }

    public func share(kind: String, principal: String) async -> Bool {
        guard let id = openID else { return false }
        let who = principal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !who.isEmpty else { return false }
        let done = await act { client in
            do {
                _ = try await client.addKnowledgeShare(id, kind: kind, principal: who)
            } catch let error as APIError where error.code.known == .not_found && !error.detail.isEmpty {
                // "No such user": the server's words, not that something is gone.
                throw APIError(status: error.status, code: Open(.invalid_request), detail: error.detail)
            }
        }
        if done { await readShares() }
        return done
    }

    public func stopSharing(_ share: KnowledgeShare) async {
        guard let id = openID else { return }
        if await act({ try await $0.removeKnowledgeShare(id, kind: share.kind, principal: share.principal) }) {
            await readShares()
        }
    }
}
#endif
