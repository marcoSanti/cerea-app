#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A line found by a search, cut into the parts that matched and those that did not.
public struct SnippetPart: Equatable, Sendable {
    public var text: String
    public var found: Bool

    /// `spans` are UTF-16 offsets, the end not included. One that does not fit is left unmarked.
    public static func parts(_ snippet: ConversationSummary.Snippet) -> [SnippetPart] {
        let units = Array(snippet.text.utf16)
        func text(_ from: Int, _ to: Int) -> String { String(decoding: units[from..<to], as: UTF16.self) }
        var out: [SnippetPart] = []
        var at = 0
        for span in snippet.spans {
            guard span.start >= at, span.end > span.start, span.end <= units.count else { continue }
            if span.start > at { out.append(SnippetPart(text: text(at, span.start), found: false)) }
            out.append(SnippetPart(text: text(span.start, span.end), found: true))
            at = span.end
        }
        if at < units.count { out.append(SnippetPart(text: text(at, units.count), found: false)) }
        return out
    }
}

/// The "All Chats" page: every chat, newest first, or the ones a search finds, or the archived ones.
@MainActor
@Observable
public final class ChatsModel {
    public enum Tab: Hashable, Sendable { case chats, archived }

    public private(set) var tab = Tab.chats
    /// What is typed. `typed` or `submit` make it what is searched for.
    public var input = ""
    /// What the list shown is filtered by.
    public private(set) var query = ""
    public private(set) var rows: [ConversationSummary] = []
    public private(set) var phase = ListPhase.loading
    public private(set) var hasMore = false
    public private(set) var readingMore = false
    public private(set) var moreFailed = false
    /// A selection being acted on: the buttons wait.
    public private(set) var acting = false
    public var picked = RowSelection()

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private var withContent = false
    @ObservationIgnored private var pager: CursorPager<ConversationSummary>?
    /// Raised by each new tab or search: a late answer to an old one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var waiting: [Task<Void, Never>] = []
    /// Filled by hand, for pictures: nothing is read.
    @ObservationIgnored private var fixed = false

    public init(_ context: PageContext,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.context = context
        self.sleep = sleep
    }

    public var searching: Bool { !query.allSatisfy(\.isWhitespace) }

    #if DEBUG
    public func fill(_ rows: [ConversationSummary], tab: Tab = .chats, words: String = "", phase: ListPhase = .loaded,
                     hasMore: Bool = false) {
        fixed = true
        self.rows = rows
        self.tab = tab
        input = words
        query = words
        self.phase = phase
        self.hasMore = hasMore
    }
    #endif

    public func open() async {
        guard !fixed else { return }
        if pager == nil { await start() } else { await reload() }
    }

    public func show(_ tab: Tab) async {
        guard tab != self.tab else { return }
        stopWaiting()
        self.tab = tab
        input = ""
        query = ""
        withContent = false
        rows = []
        await start()
    }

    /// The words changed: titles are searched after a short pause, the text of messages once the
    /// user stops or ends a word.
    public func typed() {
        stopWaiting()
        let ended = input.last?.isWhitespace == true
        waiting = [later(0.25) { await $0.run(content: ended) }, later(0.9) { await $0.run(content: true) }]
    }

    /// Return: at once, messages too.
    public func submit() async {
        stopWaiting()
        await run(content: true)
    }

    private func later(_ seconds: Double, _ act: @escaping @MainActor (ChatsModel) async -> Void) -> Task<Void, Never> {
        Task { [weak self, sleep] in
            do { try await sleep(seconds) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await act(self)
        }
    }

    private func stopWaiting() {
        waiting.forEach { $0.cancel() }
        waiting = []
    }

    private func run(content: Bool) async {
        let words = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // One letter is not worth reading every message for.
        let deep = content && words.filter { $0.isLetter || $0.isNumber }.count >= 2
        guard words != query || deep != withContent else { return }
        query = words
        withContent = deep
        await start()
    }

    private func start() async {
        generation += 1
        let mine = generation
        picked.clear()
        let client = context.client
        let words = query, deep = withContent, archived = tab == .archived
        let pager = CursorPager<ConversationSummary> {
            try await client.conversations(cursor: $0, search: words, content: words.isEmpty ? nil : deep, archived: archived)
        }
        self.pager = pager
        hasMore = false
        readingMore = false
        moreFailed = false
        if rows.isEmpty { phase = .loading }
        guard let answer = await context.attempt({ try await pager.loadMore() }), mine == generation else { return }
        switch answer {
        case .success(let items):
            await took(items, from: pager, mine)
        case .failure(let problem):
            rows = []
            phase = .failed(problem)
        }
    }

    private func took(_ items: [ConversationSummary], from pager: CursorPager<ConversationSummary>, _ mine: Int) async {
        let more = await pager.hasMore
        guard mine == generation else { return }
        rows = items.filter { ($0.archivedAt != nil) == (tab == .archived) }
        hasMore = more
        phase = .loaded
        picked.keep(only: rows.map(\.id))
    }

    /// Chats changed, here or elsewhere: read again as far as was read.
    public func reload() async {
        guard !fixed else { return }
        guard let pager, phase == .loaded else { return await start() }
        let mine = generation
        // What is there stays if this fails.
        guard case .success(let items)? = await context.attempt({ try await pager.refresh() }), mine == generation else { return }
        await took(items, from: pager, mine)
    }

    public func more() async {
        guard let pager, hasMore, !readingMore else { return }
        let mine = generation
        readingMore = true
        moreFailed = false
        let answer = await context.attempt { try await pager.loadMore() }
        guard mine == generation else { return }
        readingMore = false
        switch answer {
        case .success(let items): await took(items, from: pager, mine)
        case .failure: moreFailed = true
        case nil: break
        }
    }

    /// The rows chosen, in the order shown.
    public var chosen: [ConversationSummary] { rows.filter { picked.contains($0.id) } }

    /// Those it failed for stay chosen, and are what it returns: all of them when another action
    /// still runs.
    @discardableResult
    public func act(_ action: ChatAction, on ids: [String], sessions: SessionsDecision = .nothing) async -> [String] {
        guard !ids.isEmpty, !acting else { return ids }
        acting = true
        let failed = await context.act(action, on: ids, sessions: sessions)
        acting = false
        await reload()
        picked.finished(ids, failed: failed)
        return failed
    }
}
#endif
