import CereaCore
import SwiftUI
import WebKit

/// A page, a drawing, a diagram or a deck in a web view with no network of its own, nothing of
/// Cerea's and no way out. Only the libraries such pages are written for load, from their public sites.
///
/// While it is written, a page, drawing or diagram is drawn anew now and then (`LivePreview`): the new
/// one is loaded behind the shown one and takes its place when it is ready, so the last good picture
/// stays until then.
struct SealedArtifactPane: View {
    let store: MacStore
    let kind: ArtifactKind
    let content: String
    var complete = true
    /// For whoever needs to know which page is on screen, as to present it from where it stands.
    var handle: SealedPageHandle? = nil
    /// Told the errors of the page on screen.
    var problems: (@MainActor (PageProblems) -> Void)? = nil
    @State private var logo: String? = nil
    @State private var logoKnown = false
    @State private var failed = false
    @State private var progress = SealedWebView.Progress.loading
    /// What is to be on screen, and whether that is all of it.
    @State private var wanted: Wanted? = nil
    @State private var drawnAt: Date? = nil
    @State private var link: ExternalLink? = nil

    fileprivate struct Wanted: Equatable { var content: String; var complete: Bool }

    private var refused: Bool {
        failed || !SealedPolicy.canSeal(webRTCSwitch: SealedWebView.hasWebRTCSwitch, hostList: SealedWebView.hasHostList)
    }

    private var problem: String? {
        switch progress {
        case .failed: L("This page didn't load.")
        case .stopped: L("This page stopped working. Close it and open it again.")
        default: nil
        }
    }

    private func page(_ content: String) -> String {
        switch kind {
        case .svg: SealedDocuments.svg(content)
        case .mermaid: SealedDocuments.mermaid(content)
        case .react: SealedDocuments.react(content)
        case .slides:
            SealedDocuments.slides(content, labels: SealedDocuments.SlideLabels(
                previous: L("Previous slide"), next: L("Next slide"), overview: L("All slides"), notes: L("Speaker notes")),
                                   logo: logo)
        default: content
        }
    }

    var body: some View {
        Group {
            if refused {
                // Never an unsealed view in its place.
                PanelMessage(text: L("This Mac can't open pages safely, so this one stays closed."), symbol: "lock.shield")
            } else if kind == .slides && !logoKnown {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    if let wanted {
                        SealedPage(html: page(wanted.content), source: wanted.content, complete: wanted.complete, diagram: kind == .mermaid, handle: handle,
                                   ask: { $link.ask($0) }, problems: problems, progress: { progress = $0 }) { failed = true }
                    }
                    if let problem {
                        PanelMessage(text: problem, symbol: "exclamationmark.triangle").background(Color.page)
                    } else if progress == .loading {
                        ProgressView(complete ? L("Opening…") : L("Writing…")).controlSize(.small)
                    }
                }
            }
        }
        .modifier(LinkQuestion(link: $link, open: store.actions.openLink))
        .task {
            guard kind == .slides else { return }
            logo = await store.slideLogo(for: content)
            logoKnown = true
        }
        // A newer text ends this and starts the wait again.
        .task(id: Wanted(content: content, complete: complete)) {
            guard let delay = LivePreview.delay(kind: kind, content: content, complete: complete,
                                                sinceLast: drawnAt.map { -$0.timeIntervalSinceNow }) else { return }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            drawnAt = Date()
            wanted = Wanted(content: content, complete: complete)
        }
    }
}

@MainActor final class SealedPageHandle {
    weak var view: SealedWebView?
    /// The content that view was drawn from.
    var holds: String?
    var onScreen: PageOnScreen? {
        guard let view, let holds else { return nil }
        return PageOnScreen(view: ObjectIdentifier(view), content: holds)
    }
    /// The slide to open on, and whether the page is to take the keyboard.
    var start: [Int]?
    var takesKeyboard = false
}

private struct ScrollThroughKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// A page drawn inside a scrolling document.
    var pageLetsScrollThrough: Bool {
        get { self[ScrollThroughKey.self] }
        set { self[ScrollThroughKey.self] = newValue }
    }
}

private struct SealedPage: NSViewRepresentable {
    let html: String
    /// What `html` was made from.
    let source: String
    let complete: Bool
    let diagram: Bool
    let handle: SealedPageHandle?
    /// A link of the page was clicked.
    let ask: @MainActor (URL) -> Void
    let problems: (@MainActor (PageProblems) -> Void)?
    let progress: @MainActor (SealedWebView.Progress) -> Void
    let failed: @MainActor () -> Void

    /// A page that has not loaded by then is said not to have.
    private static let limit = Duration.seconds(20)

    /// The page on screen and the one that is being loaded to take its place.
    @MainActor final class Holder {
        let session = SealedWebView.Session()
        var scrollThrough = false
        weak var container: NSView?
        var shown: SealedWebView?
        var shownHTML: String?
        /// A page whose script never ended: not tried again.
        var givenUp: String?
        /// The page that is being loaded: it goes with the pane too.
        var loading: SealedWebView?
        var next: (html: String, source: String, complete: Bool)?
        var busy = false
        var closed = false
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        context.coordinator.container = container
        context.coordinator.scrollThrough = context.environment.pageLetsScrollThrough
        want(context.coordinator)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) { want(context.coordinator) }

    private func want(_ holder: Holder) {
        if html == holder.shownHTML || html == holder.givenUp {
            holder.next = nil
            return
        }
        holder.next = (html, source, complete)
        guard !holder.busy else { return }
        holder.busy = true
        Task { @MainActor in
            // One load at a time, then the newest of what arrived meanwhile.
            while !holder.closed, let next = holder.next {
                holder.next = nil
                if next.html != holder.shownHTML, next.html != holder.givenUp {
                    await draw(next.html, source: next.source, complete: next.complete, holder)
                }
            }
            holder.busy = false
        }
    }

    private func draw(_ html: String, source: String, complete: Bool, _ holder: Holder) async {
        let first = holder.shown == nil
        // Counted from here: making the view can be what never ends.
        let started = Date()
        guard let view = try? await SealedWebView.make(html: html, policy: SealedPolicy(kind: .artifact), session: holder.session) else {
            return failed()
        }
        guard !holder.closed, let container = holder.container else { return view.close() }
        holder.loading = view
        defer { holder.loading = nil }
        let ask = ask
        if holder.scrollThrough { view.letScrollThrough() }
        view.linkClicked = ask
        view.webView.frame = container.bounds
        view.webView.autoresizingMask = [.width, .height]
        // Behind what is shown, so that it is laid out and drawn before it is seen.
        if let shown = holder.shown?.webView {
            container.addSubview(view.webView, positioned: .below, relativeTo: shown)
        } else {
            container.addSubview(view.webView)
        }
        view.load()
        let limit = Double(Self.limit.components.seconds)
        let left = { limit + started.timeIntervalSinceNow }
        let timedOut = { left() <= 0 }
        while !holder.closed, view.progress == .loading, !timedOut() { try? await Task.sleep(for: .milliseconds(50)) }
        var drawn: Bool? = nil
        var silent = false
        if diagram, !holder.closed {
            while !holder.closed, view.progress != .stopped, !timedOut() {
                guard case .answered(let answer) = await view.drawn(within: left()) else {
                    silent = true
                    break
                }
                drawn = answer
                if drawn != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A script that never ends keeps the page loading: it does not answer either.
            if !holder.closed, !silent, drawn == nil, view.progress == .loading {
                silent = await view.drawn(within: 1) == .silent
            }
        }
        guard !holder.closed else { return view.close() }
        // Its script never ended: the page is given up, and the last picture stays.
        if silent {
            holder.givenUp = html
            view.close()
            noteLatest(holder)
            if complete { progress(.failed) }
            return
        }
        // Its own content is there; a library that never came must not hide it.
        let usable = view.progress == .loaded || (view.progress == .loading && view.committed)
        // Half a diagram that can't be drawn yet: the last picture stays.
        if !complete && (!usable || (diagram && drawn != true)) {
            view.close()
            noteLatest(holder)
            return
        }
        if !usable && !first {
            view.close()
            noteLatest(holder)
            return progress(.failed)
        }
        if !first { try? await Task.sleep(for: .milliseconds(150)) }
        guard !holder.closed else { return view.close() }
        holder.shown?.close()
        holder.shown = view
        holder.shownHTML = usable ? html : nil
        noteLatest(holder)
        view.progressChanged = progress
        view.problemsChanged = problems
        problems?(view.problems)
        progress(usable ? .loaded : view.progress == .stopped ? .stopped : .failed)
        guard let handle, usable else { return }
        handle.view = view
        handle.holds = source
        if handle.takesKeyboard { view.webView?.window?.makeFirstResponder(view.webView) }
        if let start = handle.start {
            handle.start = nil
            await view.show(slide: start)
        }
    }

    private func noteLatest(_ holder: Holder) {
        #if DEBUG
        SealedWebView.latest = holder.shown
        #endif
    }

    static func dismantleNSView(_ view: NSView, coordinator: Holder) {
        coordinator.closed = true
        coordinator.loading?.close()
        coordinator.loading = nil
        coordinator.shown?.close()
        coordinator.shown = nil
    }
}
