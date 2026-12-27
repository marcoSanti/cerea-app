import AppKit
import CereaCore
import SwiftUI

/// The whole transcript, behind this one view: it takes the window's state and closures only, so
/// another renderer (one NSTextView, say) can stand in for it.
struct TranscriptView: View {
    @Bindable var store: MacStore
    /// Nil: the chat. Else the session shown there.
    var place: AgentPlace? = nil

    @State private var offersJump = false
    @State private var jumps = 0
    @State private var holds = 0
    @State private var scroller = TranscriptScroller()
    @State private var rail = RailTracker()
    /// Until then the view is on its way to a message of the rail.
    @State private var jumpingUntil = Date.distantPast
    /// Where that way leads.
    @State private var jumpTarget: String? = nil
    /// The messages of a chat that are laid out, from `first` on.
    @State private var listed: Listed? = nil
    @Environment(\.textScale) private var scale

    private struct Listed: Equatable {
        var chat: String?
        var first: String
        var count: Int
        /// All the branch's messages, listed or not.
        var path: [String]
    }

    private static let end = "end"
    private static let top: CGFloat = 20
    /// The row above the first message, while there are older ones.
    private static let earlierHeight: CGFloat = 32

    private var session: SessionState? { place.flatMap { store.session(in: $0) } }
    private var state: TranscriptState {
        place == nil ? store.transcript : session?.transcript ?? TranscriptState(phase: .loading)
    }
    /// A reply is being written.
    private var live: Bool { place == nil ? store.composer.streaming : session?.turn == .running }
    /// The message a search found, once it is listed.
    private var target: String? {
        guard place == nil, let wanted = store.scrollTarget, state.messages.contains(where: { $0.id == wanted }) else { return nil }
        return wanted
    }
    private var sent: Int {
        switch place {
        case nil: store.toBottom
        case .window?: store.sessionToBottom
        case .beside?: store.besideToBottom
        }
    }
    /// The chat has a rail; a session has none.
    private var railed: Bool { place == nil }
    /// The bar of a scroller that is always there takes room at the edge.
    private var railInset: CGFloat { NSScroller.preferredScrollerStyle == .legacy ? 19 : 4 }
    private var gutter: CGFloat { place == .beside ? 14 : Metrics.gutter }

    /// Where the laid out messages begin: a long chat shows its newest ones and lays out older ones
    /// as the user comes to them. A session is laid out whole.
    private var start: Int {
        guard place == nil else { return 0 }
        let messages = state.messages
        var start: Int
        if let listed, listed.chat == state.chat {
            start = TranscriptWindow.start(at: listed.first, count: listed.count, previous: listed.path,
                                           now: messages.map(\.id))
        } else {
            start = TranscriptWindow.start(before: messages.count, weight: TranscriptWindow.opening) {
                Self.weight(messages[$0])
            }
        }
        // What is gone to, or waits for the user, is laid out wherever it is.
        let wanted = [store.scrollTarget, finding ? store.find.state.hit?.message : nil].compactMap { $0 }
        if let other = messages[..<start].firstIndex(where: { message in
            wanted.contains(message.id) || message.blocks.contains { $0.openAsk != nil }
        }) { start = other }
        return start
    }

    /// About the characters a message shows: folded and carded blocks are short.
    private static func weight(_ message: MessageState) -> Int {
        FoldedBlocks.of(BlockState.keyed(message.blocks), streaming: message.streaming).reduce(0) { sum, item in
            // A run of steps is one line.
            guard case .block(let block, let fold) = item.kind else { return sum + 100 }
            if fold != nil { return sum }
            if case .markdown(let text) = block {
                // A long message of the user's is folded.
                return sum + (message.role == .user ? min(text.utf8.count, 1200) : text.utf8.count)
            }
            return sum + 200
        }
    }

    private var listing: Listed? {
        let messages = state.messages, start = self.start
        guard start < messages.count else { return nil }
        return Listed(chat: state.chat, first: messages[start].id, count: messages.count - start,
                      path: messages.map(\.id))
    }

    /// Lays out some more of what is already there: a step, about one message.
    private func listEarlier() {
        let messages = state.messages, start = self.start
        func before(_ weight: Int) -> Int {
            TranscriptWindow.start(before: start, least: 1, weight: weight) { Self.weight(messages[$0]) }
        }
        var from = before(TranscriptWindow.step)
        // The view stays where it is, also under a moving hand. Where it can't, `keep` puts it back.
        let exact = EarlierMessages.keepsFromEnd(listed: messages.count - from, lazyAbove: lazyAbove, live: live,
                                                 going: target != nil || Date() < jumpingUntil)
        if !exact { from = before(TranscriptWindow.largeStep) }
        guard from < messages.count, from < start else { return }
        if exact {
            scroller.view?.keepPlace()
        } else {
            scroller.view?.releasePlace()
        }
        listed = Listed(chat: state.chat, first: messages[from].id, count: messages.count - from,
                        path: messages.map(\.id))
    }

    /// What has arrived; a fold the user opens is not in it.
    private var stamp: TranscriptStamp {
        TranscriptStamp(rows: state.messages[start...].map { message -> TranscriptStamp.Row in
            var pictures = 0
            for case .images(let images) in message.blocks { pictures += images.filter { $0.data != nil }.count }
            return TranscriptStamp.Row(id: message.id, blocks: message.blocks.count, pictures: pictures)
        }, scale: Double(scale))
    }

    private var finding: Bool { place != .beside && store.find.shown }
    private var marks: FindMarks? {
        guard finding, !store.find.state.query.isEmpty else { return nil }
        return FindMarks(query: store.find.state.query, place: store.find.state.hit?.place,
                         ordinal: store.find.state.hit?.ordinal ?? 0)
    }
    /// Enough is typed to read older messages for it.
    private var searchesHistory: Bool { store.find.text.count >= FindPacing.lettersForHistory }
    /// The first message while older ones are still to be searched.
    private var unsearched: String? { finding && searchesHistory ? readsEarlier : nil }

    /// The chat beside is not searched. A session's folds are kept under its key.
    private func search() {
        guard place != .beside else { return }
        store.find.update(state.messages, prefix: place == nil ? "" : session?.draftKey ?? "")
    }

    /// More messages than this are laid out lazily.
    private var lazyAbove: Int { place == nil ? 200 : 40 }

    var body: some View {
        #if DEBUG
        let _ = OpeningClock.shared.count(.transcriptBody)
        #endif
        VStack(spacing: 0) {
            if finding {
                FindBar(store: store, reading: searchesHistory && state.hasEarlier && !state.earlierFailed,
                        failed: state.earlierFailed, retry: { loadEarlier() })
            }
            transcript
        }
        .onChange(of: store.find.text, initial: true) { _, _ in search() }
        .onChange(of: state.messages) { _, _ in search() }
        .onChange(of: unsearched, initial: true) { _, first in if first != nil { loadEarlier() } }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Rows laid out lazily only estimate their height, and a view at the end of an
                // estimate can be blank: a chat of a usual length is laid out whole. A chat grows by
                // steps as it is scrolled up, so its stack changes only far up: the change moves the view.
                VStack(spacing: 0) {
                    if state.messages.count - start > lazyAbove {
                        LazyVStack(alignment: .leading, spacing: 0) { rows }
                    } else {
                        VStack(alignment: .leading, spacing: 0) { rows }
                    }
                }
                .frame(maxWidth: Metrics.column)
                .padding(.horizontal, gutter).padding(.top, Self.top).padding(.bottom, 12)
                .frame(maxWidth: .infinity)
                .background(ScrollFollower(jump: jumps + sent, live: live, stamp: stamp, hold: holds,
                                           earlier: asksEarlier,
                                           // Not where the rows are lazy: what is above is estimated.
                                           ahead: place == nil && state.messages.count - start <= lazyAbove,
                                           onNearTop: { if start > 0 { listEarlier() } else { loadEarlier() } },
                                           scroller: scroller,
                                           rail: railed ? rail : nil,
                                           onResized: { proxy.scrollTo(Self.end, anchor: .bottom) }) { offersJump = $0 })
            }
            .environment(\.findMarks, marks)
            .environment(\.selectsWhenPointed, true)
            .onChange(of: store.find.jumps) { _, _ in if finding { showFound(proxy) } }
            .onChange(of: target, initial: true) { _, found in
                guard let found else { return }
                let way = holds + 1
                holds = way
                // A message of the rail can arrive long after it was asked for.
                if railed { jumpTarget = found; jumpingUntil = Date().addingTimeInterval(0.8) }
                // After the list, which starts at its end, has settled; and once more when rows above are measured.
                for delay in [0.1, 0.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(found, anchor: .top) }
                }
                arrives(way, after: 0.5)
                store.scrollTarget = nil
            }
            .onChange(of: listing, initial: true) { _, now in if let now { listed = now } }
            .onChange(of: listing?.first) { old, _ in
                guard let old, let i = state.messages.firstIndex(where: { $0.id == old }), i > start else { return }
                keep(old, proxy)
            }
        }
        .overlay(alignment: .bottom) {
            if offersJump {
                Button { jumps += 1 } label: {
                    Label(L("Jump to Latest"), systemImage: "arrow.down").textFont(12, .medium)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.line))
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
            }
        }
        .overlay(alignment: .trailing) {
            if railed {
                MessageRailView(ticks: state.rail, tracker: rail, answer: { store.actions.railAnswer($0) },
                                jump: { jump(to: $0) }, shownAtStart: store.sampleRail)
                    .padding(.trailing, railInset)
            }
        }
        .accessibilityLabel(L("Transcript"))
    }

    /// Opens what hides the occurrence and brings it into view.
    private func showFound(_ proxy: ScrollViewProxy) {
        guard let hit = store.find.state.hit else { return }
        for fold in hit.opens { store.folds[fold, otherwise: false] = true }
        let way = holds + 1
        holds = way
        // The message first: a long chat has no rows far from the view. Then the words in it, at the
        // same height in the view as in their text, so that they are on screen however long it is.
        proxy.scrollTo(hit.message, anchor: .top)
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if store.find.state.hit == hit { proxy.scrollTo(hit.place, anchor: UnitPoint(x: 0, y: hit.fraction)) }
            }
        }
        arrives(way, after: 0.3)
    }

    /// The last scroll to a message comes after `delay`: once it has happened, the view may follow again.
    private func arrives(_ way: Int, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { scroller.view?.arrived(way) }
        }
    }

    /// Goes to a message the user wrote, listing it first when it is on a page not shown yet.
    private func jump(to id: String) {
        rail.jumped = id
        if !state.messages.contains(where: { $0.id == id }) && !store.actions.revealRail(id) {
            rail.jumped = nil
            return
        }
        jumpTarget = id
        jumpingUntil = Date().addingTimeInterval(0.8)
        store.scrollTarget = id
    }

    @ViewBuilder private var rows: some View {
        let from = start
        if from > 0 || state.hasEarlier { earlier(unlisted: from > 0) }
        else if place == nil, state.instructions != nil { InstructionsPill(store: store) }
        ForEach(state.messages[from...]) { message in
            MessageView(message: message, isLast: message.id == state.messages.last?.id, store: store)
                .followsPointerForItsParts()
                .background { if railed && message.role == .user { RailAnchor(id: message.id, tracker: rail) } }
                .id(message.id)
        }
        // A turn that has not answered yet has no reply to carry the ridge.
        // A message queued behind a reply that is still being written is not one of those.
        if session?.turn == .running, state.messages.last?.role == .user, !state.messages.contains(where: \.streaming) {
            WorkingRidgeView(frozen: store.sampleRidge, still: store.sampleStill)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Color.clear.frame(height: 1).id(Self.end)
    }

    /// Older messages are laid out, or asked for, some screens before the user reaches them
    /// (`EarlierMessages`); nil while they can't be.
    /// It names the first one laid out and how many are there, so that each step asks again.
    private var asksEarlier: String? {
        let start = self.start
        guard let first = start > 0 ? state.messages[start].id : readsEarlier else { return nil }
        return "\(first) \(state.messages.count)"
    }

    /// The first message, while older ones can be asked of the server.
    private var readsEarlier: String? {
        guard state.hasEarlier, !state.loadingEarlier, !state.earlierFailed else { return nil }
        return state.messages.first?.id
    }

    private func loadEarlier() {
        if place == nil { store.actions.loadEarlier() }
        else if let ref = session?.ref { store.agentsActions?.loadEarlier(ref) }
    }

    /// Older messages were put above `first`: what was on screen stays there. A view that follows
    /// the end stays at the end.
    private func keep(_ first: String, _ proxy: ScrollViewProxy) {
        // On the way to a message: what arrived above it moved it, so go there again.
        if let wanted = target ?? (Date() < jumpingUntil ? jumpTarget : nil) {
            if scroller.view?.userMoves != true {
                proxy.scrollTo(wanted, anchor: .top)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    if scroller.view?.userMoves != true { proxy.scrollTo(wanted, anchor: .top) }
                }
            }
            return
        }
        guard let view = scroller.view, !view.keepsPlace, !view.following, let offset = view.offset else { return }
        let stood = Double(Self.top + Self.earlierHeight)
        let place = {
            proxy.scrollTo(first, anchor: .top)
            DispatchQueue.main.async {
                if let moved = view.offset { view.keep(at: EarlierMessages.kept(moved: moved, first: stood, offset: offset)) }
            }
        }
        place()
        // Rows above are measured as they come into view: once more, unless the user has moved.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if !view.userMoves { place() }
        }
    }

    /// Loading by itself; only a failed load asks the user.
    @ViewBuilder private func earlier(unlisted: Bool) -> some View {
        if state.earlierFailed && !state.loadingEarlier && !unlisted {
            HStack(spacing: 8) {
                Text(L("Earlier messages couldn't be loaded.")).textFont(12).foregroundStyle(Color.danger)
                Button(L("Try Again")) { loadEarlier() }.buttonStyle(AppButtonStyle())
            }
            .frame(maxWidth: .infinity, minHeight: Self.earlierHeight)
        } else {
            ProgressView().controlSize(.small)
                .opacity(state.loadingEarlier ? 1 : 0)
                .accessibilityLabel(L("Loading earlier messages…"))
                .accessibilityHidden(!state.loadingEarlier)
                .frame(maxWidth: .infinity, minHeight: Self.earlierHeight)
        }
    }
}
