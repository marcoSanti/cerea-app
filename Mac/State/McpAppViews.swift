import AppKit
import CereaCore
import Observation

/// A message a tool's page suggests, shown above the message box and never written into it.
struct McpAppSuggestion: Equatable {
    var chat: String?
    var from: String
    var text: String
}

/// One tool's page that runs: its session and its web view. Kept while it is near what is seen of
/// its chat, while it asks something or a call runs, among the few seen last, and longer once the user used it.
@MainActor @Observable
final class McpAppView {
    let session: McpAppSession
    /// Nil until it is made, and again once the page is closed.
    private(set) var web: SealedWebView?
    /// The web view could not be made.
    private(set) var failed = false
    @ObservationIgnored private var making = false
    @ObservationIgnored private var made = -1

    init(session: McpAppSession) {
        self.session = session
        // Also while no card shows it.
        session.ended = { [weak self] in self?.closeWeb() }
    }

    static var canSeal: Bool {
        SealedPolicy.canSeal(webRTCSwitch: SealedWebView.hasWebRTCSwitch, hostList: SealedWebView.hasHostList)
    }

    /// Brings the web view to what the session says. Called again whenever that changes.
    func sync() async {
        guard Self.canSeal else { return }
        await session.load()
        if session.phase != .ready || made != session.generation { closeWeb() }
        guard session.phase == .ready, web == nil, !making, let document = session.document else { return }
        making = true
        defer { making = false }
        let generation = session.generation
        let session = session
        let view = try? await SealedWebView.make(html: document, policy: session.policy, app: { text, mainFrame in
            Task { @MainActor in await session.receive(text, mainFrame: mainFrame, generation: generation) }
        })
        guard let view else { failed = true; return }
        guard session.phase == .ready, generation == session.generation else { return view.close() }
        made = generation
        session.post = { [weak view] in view?.post($0) }
        view.progressChanged = { [weak session] progress in
            if progress == .failed || progress == .stopped { session?.stopped() }
        }
        web = view
        view.load()
    }

    private func closeWeb() {
        web?.close()
        web = nil
    }

    func close() {
        session.close()
        closeWeb()
    }
}

@MainActor @Observable
final class McpAppViews {
    /// The page that fills the window.
    private(set) var fullScreen: String?
    private(set) var suggestion: McpAppSuggestion?
    /// The pages that run, by their card.
    private var views: [String: McpAppView] = [:]
    @ObservationIgnored private var keeper = McpAppKeeper()
    /// How tall each card was, to keep its place while its page does not run.
    @ObservationIgnored private var heights: [String: CGFloat] = [:]
    @ObservationIgnored private var gate = McpAppSuggestionGate()
    /// Says aloud that a page asks something.
    @ObservationIgnored var announce: (@MainActor () -> Void)?

    /// A card came near what is seen of its chat, or left it.
    func seen(_ id: String, near: Bool) {
        keeper.seen(id, near: near)
        release()
    }

    /// Makes the page of a call run, once. `chat`: the one it is shown in.
    func start(_ app: LiveApp, chat: String?, make: @MainActor (LiveApp) -> McpAppSession?) {
        // Kept when only what is stored of its data changed, as when the reply ends.
        if let held = views[app.id], held.session.app.samePage(as: app) { return }
        views.removeValue(forKey: app.id)?.close()
        guard let session = make(app) else { return }
        session.suggest = { [weak self] text, server in
            guard let self, self.gate.allow(at: Date()) else { return false }
            self.suggestion = McpAppSuggestion(chat: chat, from: server, text: text)
            return true
        }
        session.asked = { [weak self] in self?.announce?() }
        views[app.id] = McpAppView(session: session)
        keeper.started(app.id)
        release()
    }

    private func release() {
        var holding = Set(views.filter {
            !$0.value.session.asks.isEmpty || $0.value.session.link != nil || $0.value.session.calling
        }.keys)
        if let fullScreen { holding.insert(fullScreen) }
        let used = Set(views.filter { $0.value.session.inUse }.keys)
        for id in keeper.release(holding: holding, used: used) { views.removeValue(forKey: id)?.close() }
    }

    func height(_ id: String) -> CGFloat { heights[id] ?? CGFloat(McpAppSession.initialHeight) }

    func remember(height: CGFloat, of id: String) {
        if views[id] != nil, height > 0 { heights[id] = height }
    }

    subscript(id: String) -> McpAppView? { views[id] }

    /// One page at a time has the window.
    func setFullScreen(_ id: String, _ on: Bool, byUser: Bool) {
        if on, let other = fullScreen, other != id { views[other]?.session.setFullScreen(false, byUser: false) }
        if byUser { views[id]?.session.setFullScreen(on, byUser: true) }
        if on { fullScreen = id } else if fullScreen == id { fullScreen = nil }
    }

    func dismissSuggestion() { suggestion = nil }

    func closeAll() {
        for view in views.values { view.close() }
        views = [:]
        keeper = McpAppKeeper()
        heights = [:]
        fullScreen = nil
        suggestion = nil
        gate = McpAppSuggestionGate()
    }
}
