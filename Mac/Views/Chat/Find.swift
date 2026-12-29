import AppKit
import CereaCore
import SwiftUI

/// Find in the chat that is open: what is typed, the occurrences and the one shown.
@Observable
final class TranscriptFind {
    var shown = false
    var text = ""
    private(set) var state = ChatFind()
    /// Raised to put the keyboard in the field.
    private(set) var focus = 0
    /// Raised when another occurrence is to be scrolled to.
    private(set) var jumps = 0
    @ObservationIgnored private var cache: [String: (message: MessageState, segments: [FindSegment])] = [:]
    @ObservationIgnored private var scanner = FindScanner()
    /// What is to be searched: the messages shown, and what their folds' keys begin with.
    @ObservationIgnored private var messages: [MessageState] = []
    @ObservationIgnored private var prefix = ""
    /// The words the run that is due or under way is for.
    @ObservationIgnored private var asked = ""
    @ObservationIgnored private var due: Task<Void, Never>?
    /// Raised for each change of the messages: a run that took an older one is followed by another.
    @ObservationIgnored private var changes = 0

    func open() {
        shown = true
        focus += 1
    }

    func close() {
        shown = false
        text = ""
        state = ChatFind()
        due?.cancel()
        due = nil
        asked = ""
        messages = []
        cache = [:]
        scanner = FindScanner()
    }

    /// The words or the messages changed.
    @MainActor func update(_ messages: [MessageState], prefix: String) {
        guard shown else { return }
        if prefix != self.prefix { cache = [:] }
        self.messages = messages
        self.prefix = prefix
        changes += 1
        if text.isEmpty {
            due?.cancel()
            due = nil
            asked = ""
            if state != ChatFind() { state = ChatFind() }
        } else if text != asked {
            // Each key starts the wait again.
            run(after: FindPacing.delay(typed: true, streaming: false))
        } else if due == nil {
            // One that is due takes the newest messages when it starts.
            run(after: FindPacing.delay(typed: false, streaming: messages.last?.streaming == true))
        }
    }

    @MainActor func step(_ by: Int) {
        // Return before the wait is over: search now, which shows the last occurrence.
        if state.query != text, !text.isEmpty { return run(after: 0) }
        state.step(by)
        if state.hit != nil { jumps += 1 }
    }

    /// "3 of 12", or nothing while nothing is typed.
    var summary: String {
        guard !text.isEmpty, state.query == text else { return "" }
        guard let current = state.current else { return L("No results") }
        return L("\(current + 1) of \(state.hits.count)")
    }

    @MainActor private func run(after delay: Double) {
        due?.cancel()
        asked = text
        due = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            let taken = changes, words = asked
            var pieces: [[FindSegment]] = []
            for (index, message) in messages.enumerated() {
                // A long history is read a few messages at a time, so that the window stays usable.
                if index % 10 == 9 {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
                pieces.append(segments(of: message))
            }
            let hits = await scanner.hits(query: words, messages: pieces)
            guard !Task.isCancelled else { return }
            show(words, hits)
            due = nil
            if changes != taken {
                run(after: FindPacing.delay(typed: false, streaming: messages.last?.streaming == true))
            }
        }
    }

    @MainActor private func show(_ words: String, _ hits: [FindHit]) {
        let before = state.hit, last = state.query
        var next = state
        next.update(query: words, hits: hits)
        // Only a change redraws the rows.
        if next != state { state = next }
        guard let hit = state.hit else { return }
        if last != words || before.map({ !$0.same(as: hit) }) ?? true { jumps += 1 }
    }

    @MainActor private func segments(of message: MessageState) -> [FindSegment] {
        if let held = cache[message.id], held.message == message { return held.segments }
        let segments = FindText.segments(of: message, prefix: prefix)
        cache[message.id] = (message, segments)
        return segments
    }
}

extension MacStore {
    /// A chat or session is shown, whose text can be searched.
    var canFind: Bool { page == nil && (openHead != nil || selection != nil) }
}

/// The text of a message as its views show it, piece by piece.
@MainActor
private enum FindText {
    static func segments(of message: MessageState, prefix: String) -> [FindSegment] {
        var out: [FindSegment] = []
        if message.role == .user {
            if !message.text.isEmpty {
                out.append(FindSegment(message: message.id, place: message.id + "/text", text: message.text))
            }
            return out
        }
        for item in FoldedBlocks.of(BlockState.keyed(message.blocks), streaming: message.streaming) {
            guard case .block(let block, let run) = item.kind else { continue }
            let place = message.id + "/" + item.id
            var opens: [String] = []
            if let run { opens.append(message.id + "/" + run) }
            // Where the folds of the block are kept (see `Fold`). Those of runs have no prefix.
            let folds = ChatFind.foldKey(prefix: prefix, place: place)
            switch block {
            case .markdown(let text):
                markdown(text, message.id, place, opens, growing: message.streaming, into: &out)
            case .reasoning(let thought):
                markdown(thought.text, message.id, place, opens + [folds + "/fold"], growing: message.streaming, into: &out)
            case .tool(let tool):
                guard tool.step?.words != .loadTools else { continue }
                if let arguments = tool.arguments {
                    out.append(FindSegment(message: message.id, place: place + "/arguments", text: arguments,
                                           opens: opens + [folds + "/fold", folds + "/arguments/all"]))
                }
                if let result = tool.result, tool.hits.isEmpty, tool.passages.isEmpty {
                    out.append(FindSegment(message: message.id, place: place + "/result", text: result,
                                           opens: opens + [folds + "/fold", folds + "/result/all"]))
                }
            case .compaction(_, let summary):
                if let summary {
                    markdown(summary, message.id, place, opens + [folds + "/summary"], growing: message.streaming, into: &out)
                }
            default:
                break
            }
        }
        return out
    }

    private static func markdown(_ text: String, _ message: String, _ place: String, _ opens: [String],
                                 growing: Bool, into out: inout [FindSegment]) {
        func add(_ part: String, _ shown: String) {
            out.append(FindSegment(message: message, place: place + "/" + part, text: shown, opens: opens))
        }
        func inline(_ s: String) -> String { InlineMarkdown.characters(s) }
        for (index, group) in MarkdownCache.groups(text, growing: growing).groups.enumerated() {
            switch group {
            case .list(let items):
                for (i, item) in items.enumerated() { add("\(index)/\(i)", inline(MarkdownText.listText(item).text)) }
            case .quote(let s):
                add("\(index)", inline(s))
            case .block(let block):
                switch block {
                case .paragraph(let s), .heading(_, let s): add("\(index)", inline(s))
                case .code(_, let code): add("\(index)", code)
                case .table(let rows):
                    for (r, row) in rows.enumerated() {
                        for (c, cell) in row.enumerated() { add("\(index)/\(r).\(c)", inline(cell)) }
                    }
                case .math, .rule, .bullet, .quote: break
                }
            }
        }
    }
}

// MARK: Highlights

/// What the text views mark: the words, and the occurrence shown.
struct FindMarks: Equatable {
    var query: String
    var place: String?
    var ordinal: Int
}

private struct FindMarksKey: EnvironmentKey { static let defaultValue: FindMarks? = nil }
private struct FindPlaceKey: EnvironmentKey { static let defaultValue = "" }

extension EnvironmentValues {
    var findMarks: FindMarks? {
        get { self[FindMarksKey.self] }
        set { self[FindMarksKey.self] = newValue }
    }
    /// Which piece of the chat a text view shows; empty where nothing is searched.
    var findPlace: String {
        get { self[FindPlaceKey.self] }
        set { self[FindPlaceKey.self] = newValue }
    }
}

extension View {
    func findPlace(_ part: String) -> some View {
        transformEnvironment(\.findPlace) { if !$0.isEmpty { $0 += "/" + part } }
    }
}

extension FindMarks {
    /// The text with the occurrences marked, the one shown more strongly.
    func marked(_ text: AttributedString, at place: String) -> AttributedString {
        var out = text
        let characters = out.characters
        for (ordinal, range) in ChatFind.ranges(of: query, in: String(characters)).enumerated() {
            let lower = out.characters.index(out.startIndex, offsetBy: range.lowerBound)
            let upper = out.characters.index(lower, offsetBy: range.count)
            let shown = place == self.place && ordinal == self.ordinal
            out[lower..<upper].backgroundColor = Color(nsColor: .findHighlightColor).opacity(shown ? 1 : 0.35)
            if shown { out[lower..<upper].foregroundColor = Color.black }
        }
        return out
    }
}

/// A text of the chat that can be searched: marked, and found again by its place.
struct FindableText: View {
    let text: AttributedString
    var place: String? = nil
    @Environment(\.findMarks) private var marks
    @Environment(\.findPlace) private var here

    var body: some View {
        let at = here.isEmpty ? "" : place.map { here + "/" + $0 } ?? here
        if at.isEmpty {
            Text(text)
        } else {
            Text(marks?.marked(text, at: at) ?? text).id(at)
        }
    }
}

// MARK: The bar

struct FindBar: View {
    @Bindable var store: MacStore
    /// Older messages are still being read for it.
    let reading: Bool
    /// They couldn't be read.
    let failed: Bool
    let retry: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var find = store.find
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").textFont(11).foregroundStyle(Color.inkFaint)
                    .accessibilityHidden(true)
                TextField(L("Find in Chat"), text: $find.text)
                    .textFieldStyle(.plain).textFont(13)
                    .focused($focused)
                    .onSubmit {
                        find.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
                        focused = true
                    }
                if reading {
                    ProgressView().controlSize(.mini).help(L("Searching earlier messages…"))
                        .accessibilityLabel(L("Searching earlier messages…"))
                }
                Text(verbatim: find.summary).textFont(12).monospacedDigit().foregroundStyle(Color.inkMuted)
                    .fixedSize()
                IconButton(symbol: "chevron.up", label: L("Previous Result"), size: 11) { find.step(-1) }
                    .disabled(find.state.hits.isEmpty)
                IconButton(symbol: "chevron.down", label: L("Next Result"), size: 11) { find.step(1) }
                    .disabled(find.state.hits.isEmpty)
                Button(L("Done")) { done() }.buttonStyle(AppButtonStyle())
            }
            if failed {
                HStack(spacing: 8) {
                    Text(L("Earlier messages couldn't be loaded, so they are not searched."))
                        .textFont(11).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                    Button(L("Try Again"), action: retry).buttonStyle(.link).textFont(11)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: 460)
        .card(radius: Radius.md)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .onExitCommand { done() }
        .onChange(of: store.find.focus, initial: true) { _, _ in
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: store.find.summary) { _, summary in
            if !summary.isEmpty { announce(summary) }
        }
    }

    private func done() {
        store.find.close()
        store.focusComposer += 1
    }

    private func announce(_ words: String) {
        guard let window = NSApp.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
