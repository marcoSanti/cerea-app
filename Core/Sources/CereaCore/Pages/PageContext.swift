#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What the pages outside a chat (projects, knowledge, tools, settings…) get from the account that is
/// signed in. One for each sign-in: a page keeps the one it was made with, and a late answer to a
/// closed one is dropped, so nothing of one account can show to another.
@MainActor
@Observable
public final class PageContext {
    @ObservationIgnored public let client: CereaClient
    /// What the server offers this user (`GET /me`). What is missing is hidden, never guessed from a version.
    public internal(set) var features: [String: Bool] = [:]
    public internal(set) var limits: Me.Limits?
    /// The web interface's pages this user can open (`GET /me`).
    public internal(set) var webPages = Me.WebPages()
    /// The step after 0.97.0: projects, knowledge, tools and the rest have calls of their own from it on.
    public internal(set) var revision = 0
    /// The Cerea version (`GET /me`).
    public internal(set) var version: String?
    /// From Cerea 0.103.0 a message sent while helpers work moves them to the background, so there is no
    /// button for it. Its API doesn't say so, only the version does.
    public var sendingMovesHelpers: Bool { version.map(Self.sendingMovesHelpers(version:)) ?? false }

    nonisolated static func sendingMovesHelpers(version: String) -> Bool {
        let numbers = version.hasPrefix("v") ? version.dropFirst() : version[...]
        let parts = numbers.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
        return (major, minor) >= (0, 103)
    }
    /// Raised when chats were changed, here or elsewhere: a page that lists them reads again.
    public internal(set) var chatsRevision = 0
    /// Raised when a schedule ran.
    public internal(set) var schedulesRevision = 0
    @ObservationIgnored public private(set) var closed = false
    @ObservationIgnored weak var engine: ChatEngine?
    @ObservationIgnored private var keptSettings: SettingsStore?
    /// See `KeptModels.swift`. Each holds the context: emptied when the account is left.
    @ObservationIgnored private var models: [String: AnyObject] = [:]
    @ObservationIgnored private var downloads: [String: Task<Void, Never>] = [:]
    /// Marks a file as from the internet.
    @ObservationIgnored var quarantine: @MainActor (URL) throws -> Void
    /// Where a file is put for the time it is sent: in the downloads folder, which is emptied at
    /// sign-out and at the next start.
    @ObservationIgnored var scratch: URL

    init(client: CereaClient, engine: ChatEngine?) {
        self.client = client; self.engine = engine
        quarantine = engine?.env.quarantine ?? { _ in }
        scratch = URL(fileURLWithPath: engine?.env.downloads ?? NSTemporaryDirectory())
    }

    /// For a file saved where the user chose: marked as from the internet before it takes its name.
    var marking: DownloadMark { { file in try await self.quarantine(file) } }

    func close() { closed = true; keptSettings = nil; models = [:] }

    func kept(_ name: String) -> AnyObject? { models[name] }
    func keep(_ model: AnyObject, as name: String) { if !closed { models[name] = model } }
    func forget(_ name: String) { models[name] = nil }

    /// One for the account, so that every screen shows the same choices.
    public var userSettings: SettingsStore {
        if let keptSettings { return keptSettings }
        let made = SettingsStore(self)
        keptSettings = made
        return made
    }

    /// The location choice while a change of it is on its way; nil otherwise.
    var shownLocationMode: String? {
        keptSettings?.saving("location") == true ? keptSettings?.settings?.locationMode : nil
    }

    /// Where the server is, for links to what only its web interface has.
    public var serverAddress: URL { client.session.server }

    public func has(_ feature: String) -> Bool { features[feature] == true }

    /// As from the sidebar, which follows at once. Returns the ids it failed for.
    public func act(_ action: ChatAction, on ids: [String], sessions: SessionsDecision = .nothing) async -> [String] {
        await engine?.act(action, on: ids, sessions: sessions) ?? ids
    }

    /// The settings as a page read or saved them, for the composer and the rest of the app.
    public func settingsChanged(_ settings: Settings?) {
        guard !closed, let settings else { return }
        engine?.adopt(settings)
    }

    /// Models, assistants or connectors changed on a page: the composer reads them again.
    public func choicesChanged() {
        guard !closed else { return }
        engine?.rereadChoices()
    }

    /// Every chat was deleted: the list and the chat on screen are read again.
    public func chatsDeleted() {
        guard !closed else { return }
        engine?.forgetAllChats()
    }

    /// Runs a request. Nil when the account is gone or the task was cancelled: then nothing is shown,
    /// and nothing is sent for an account that is gone.
    public func attempt<T: Sendable>(_ body: () async throws -> T) async -> Result<T, LiveProblem>? {
        guard !closed else { return nil }
        do {
            let value = try await body()
            guard !closed else { return nil }
            engine?.succeeded()
            return .success(value)
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) else { return nil }
            return .failure(problem(error))
        }
    }

    /// Without an engine (tests, sample pictures) only what the server said is told.
    private func problem(_ error: any Error) -> LiveProblem {
        engine?.problem(error) ?? (error as? APIError).map { ChatEngine.problem(of: $0) } ?? .other
    }

    /// How something that may need a recent sign-in ended. `cancelled`: the sign-in was given up or
    /// the account is gone, and nothing more is to be said.
    public enum Outcome: Equatable, Sendable { case done, failed(LiveProblem), cancelled }

    /// As `attempt`, for what asks for a sign-in of the last days: the browser is opened once and the
    /// request sent again after it. Returns once that is over.
    public func attemptSignedIn(_ body: @escaping @MainActor () async throws -> Void) async -> Outcome {
        guard !closed else { return .cancelled }
        do {
            try await body()
            guard !closed else { return .cancelled }
            engine?.succeeded()
            return .done
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) else { return .cancelled }
            guard case .reauthRequired(let renewal)? = error as? SignInError, let engine else {
                return .failed(problem(error))
            }
            let signedIn = await withCheckedContinuation { waiting in
                engine.renew(renewal) { waiting.resume(returning: $0) }
            }
            guard signedIn else { return .cancelled }
            switch await attempt(body) {
            case .success: return .done
            case .failure(let problem): return .failed(problem)
            case nil: return .cancelled
            }
        }
    }

    /// Says a failure above whatever is shown.
    public func show(_ what: LiveNotice.What, _ problem: LiveProblem) { engine?.show(what, problem) }

    /// Downloads into the app's own folder and marks the file, ready to be opened. `fetch` writes to the address it is given.
    public func opened(_ name: String, in folder: String, _ fetch: (URL) async throws -> Void) async -> Result<URL, LiveProblem>? {
        guard let engine else { return nil }
        let place = URL(fileURLWithPath: engine.env.downloads).appendingPathComponent(ChatEngine.fileName(folder))
        let destination = place.appendingPathComponent(ChatEngine.fileName(name))
        let quarantine = engine.env.quarantine
        // Two quick clicks would write one file twice.
        while let busy = downloads[destination.path] { await busy.value }
        let (turn, done) = AsyncStream<Void>.makeStream()
        downloads[destination.path] = Task { for await _ in turn {} }
        defer {
            downloads[destination.path] = nil
            done.finish()
        }
        let result = await attempt {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // A copy opened before is read only and is replaced.
            try? FileManager.default.removeItem(at: destination)
            try await fetch(destination)
            try quarantine(destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
            return destination
        }
        if closed { try? FileManager.default.removeItem(at: place) }
        return result
    }
}

/// How a list stands. A list that is read again keeps what it shows.
public enum ListPhase: Equatable, Sendable { case loading, loaded, failed(LiveProblem) }

/// A paged list of the server, for a page. `CursorPager` reads it: calls take turns, an item shows
/// once, and a list read again is read as far as it was.
@MainActor
@Observable
public final class ListModel<Item: Decodable & Sendable & Identifiable> where Item.ID: Sendable {
    public var items: [Item] = []
    public private(set) var phase = ListPhase.loading
    public private(set) var hasMore = false
    public private(set) var readingMore = false
    /// Why the next page did not come. `more` asks for it again.
    public private(set) var moreFailed: LiveProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let pager: CursorPager<Item>
    @ObservationIgnored private var reads = 0
    /// Filled by hand, for pictures: nothing is read.
    @ObservationIgnored private var fixed = false

    public init(_ context: PageContext, fetch: @escaping @Sendable (String?) async throws -> Page<Item>) {
        self.context = context
        pager = CursorPager(fetch: fetch)
    }

    /// The list, anew. What is shown stays until it is there.
    public func load() async {
        guard !fixed else { return }
        if case .failed = phase { phase = .loading }
        switch await read({ try await $0.refresh() }) {
        case .success: phase = .loaded
        // A list that is there is not taken away by a failed refresh.
        case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
        case nil: break
        }
    }

    public func more() async {
        guard hasMore, !readingMore, !fixed else { return }
        readingMore = true
        moreFailed = nil
        defer { readingMore = false }
        if case .failure(let problem)? = await read({ try await $0.loadMore() }) { moreFailed = problem }
    }

    /// Nil when a later read has answered already, or nothing is to be shown.
    private func read(_ body: @escaping @Sendable (CursorPager<Item>) async throws -> [Item]) async -> Result<Void, LiveProblem>? {
        reads += 1
        let read = reads, pager = pager
        switch await context.attempt({ (try await body(pager), await pager.hasMore) }) {
        case .success(let (list, more)):
            guard read > shown else { return nil }
            shown = read
            items = list
            hasMore = more
            moreFailed = nil
            return .success(())
        case .failure(let problem): return .failure(problem)
        case nil: return nil
        }
    }
    @ObservationIgnored private var shown = 0

    #if DEBUG
    /// Filled by hand, for pictures.
    public func fill(_ items: [Item], phase: ListPhase = .loaded, hasMore: Bool = false) {
        fixed = true
        self.items = items
        self.phase = phase
        self.hasMore = hasMore
    }
    #endif
}

extension LiveProblem: Error {}
#endif
