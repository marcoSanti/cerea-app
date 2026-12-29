import AppKit
import CereaCore
import Network
import WebKit

/// A web view with no network and nothing of Cerea's: its own non-persistent data store, its
/// content served by this object with the policy as a response header, and every navigation,
/// window, capture and download refused.
@MainActor
final class SealedWebView: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let pageURL = URL(string: "\(SealedPolicy.scheme)://page/index.html")!

    /// Where the page's own load stands: `failed` if it did not arrive, `stopped` if the process
    /// that draws it ended.
    enum Progress: Equatable { case loading, loaded, failed, stopped }
    private(set) var progress = Progress.loading { didSet { progressChanged?(progress) } }
    /// The page itself has arrived; what it loads may still be missing.
    private(set) var committed = false
    var progressChanged: (@MainActor (Progress) -> Void)?
    /// A web link the user clicked. Nothing has been opened or loaded: the app asks.
    var linkClicked: (@MainActor (URL) -> Void)?
    /// The errors the page raised so far.
    private(set) var problems = PageProblems()
    var problemsChanged: (@MainActor (PageProblems) -> Void)?
    private var first: WKNavigation?
    #if DEBUG
    /// For the end-to-end walk, which asks the page about itself.
    static weak var latest: SealedWebView?
    /// What happened, with the seconds since the load was asked for.
    private(set) var events: [String] = []
    private var asked = Date()
    #endif

    private func note(_ what: @autoclosure () -> String) {
        #if DEBUG
        events.append(String(format: "+%.3f s %@", Date().timeIntervalSince(asked), what()))
        #endif
    }

    /// Whether this macOS has the (private) switch that turns peer connections off.
    static var hasWebRTCSwitch: Bool {
        WKPreferences().responds(to: NSSelectorFromString("_setPeerConnectionEnabled:"))
    }

    /// Whether this macOS has the (private) list of hosts a web view may contact.
    static var hasHostList: Bool {
        WKWebViewConfiguration().responds(to: NSSelectorFromString("_setAllowedNetworkHosts:"))
    }

    private(set) var webView: WKWebView!
    private var allowedFirstLoad = false
    private let policy: SealedPolicy
    private let page: Data
    /// What the relay of an app's page posted, and whether the main frame did; nil for another page.
    private let app: (@MainActor (String, Bool) -> Void)?
    /// The world the relay runs in, which no page script reaches.
    private static let relayWorld = WKContentWorld.world(name: "CereaBridge")

    private init(policy: SealedPolicy, page: Data, app: (@MainActor (String, Bool) -> Void)?) {
        self.policy = policy
        self.page = page
        self.app = app
    }

    struct SetupFailure: Error, CustomStringConvertible { let description: String }

    /// What successive drawings of one artifact share, so that its libraries are fetched once: kept
    /// in memory only, never the app's own store, and gone with the panel.
    @MainActor final class Session {
        fileprivate let store = WKWebsiteDataStore.nonPersistent()
    }

    static func make(html: String, policy: SealedPolicy, app: (@MainActor (String, Bool) -> Void)? = nil, session: Session? = nil,
                     frame: NSRect = NSRect(x: 0, y: 0, width: 420, height: 320)) async throws -> SealedWebView {
        let view = SealedWebView(policy: policy, page: Data(html.utf8), app: app)

        let configuration = WKWebViewConfiguration()
        // Never set a proxy on the default store: it would stay there for the whole app.
        configuration.websiteDataStore = session?.store ?? .nonPersistent()
        configuration.setURLSchemeHandler(view, forURLScheme: SealedPolicy.scheme)
        try await seal(configuration, policy: policy)
        // Its own world: the page can neither call the handler nor see the script.
        let links = WKContentWorld.world(name: "CereaLinks")
        configuration.userContentController.add(view, contentWorld: links, name: PageLink.messageName)
        configuration.userContentController.addUserScript(
            WKUserScript(source: PageLink.watchScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: links))
        if policy.kind == .artifact {
            // Errors are only counted and shown; the handler takes text, from a world of its own.
            let errors = WKContentWorld.world(name: "CereaProblems")
            configuration.userContentController.add(view, contentWorld: errors, name: PageProblems.messageName)
            configuration.userContentController.addUserScript(
                WKUserScript(source: PageProblems.watchScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: errors))
            configuration.userContentController.addUserScript(
                WKUserScript(source: PageProblems.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if app != nil {
            // An app's page stands in a frame of the wrapper; only this script, which no page script
            // reaches, speaks to the app. `html` is then `McpAppDocument.wrapper`.
            configuration.userContentController.add(view, contentWorld: relayWorld, name: "mcp")
            configuration.userContentController.add(view, contentWorld: relayWorld, name: "mcpRoom")
            configuration.userContentController.addUserScript(
                WKUserScript(source: McpAppDocument.relayScript, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                             in: relayWorld))
        }

        let webView = PageView(frame: frame, configuration: configuration)
        webView.navigationDelegate = view
        webView.uiDelegate = view
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        // Files dropped on an app's page are for the message box, never for the page.
        webView.refusesDrags = app != nil
        view.webView = webView
        #if DEBUG
        latest = view
        #endif
        return view
    }

    /// Every layer that keeps a page from the network and from windows, whatever it shows: also the
    /// document editor's (`EditorSurface`). The caller has set the data store, which is never the app's.
    static func seal(_ configuration: WKWebViewConfiguration, policy: SealedPolicy) async throws {
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.add(try await ruleList(policy))
        // A proxy nothing can connect to (a multicast address refuses TCP), with no way round it.
        // Connections to this computer's own addresses do not go through it, nor do the declared hosts.
        var proxy = ProxyConfiguration(httpCONNECTProxy: NWEndpoint.hostPort(host: "224.0.0.1", port: 9))
        proxy.allowFailover = false
        proxy.excludedDomains = policy.declaredHosts
        configuration.websiteDataStore.proxyConfigurations = [proxy]
        for script in [SealedPolicy.linkGuardScript, SealedPolicy.guardScript] {
            configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        guard let hosts = policy.networkHostAllowList else {
            throw SetupFailure(description: "the policy's hosts cannot be listed")
        }
        if hasHostList {
            // Private API, reached by key-value coding (which finds `_setAllowedNetworkHosts:`).
            configuration.setValue(NSSet(array: hosts), forKey: "allowedNetworkHosts")
        }
        if hasWebRTCSwitch {
            // Private API, reached by key-value coding: WebKit has no public switch.
            configuration.preferences.setValue(false, forKey: "peerConnectionEnabled")
        }
    }

    /// The app's own shortcuts come first: a page that has the keyboard could keep them from the menu.
    private final class PageView: WKWebView {
        var letsScrollThrough = false
        var escape: (@MainActor () -> Void)?
        /// Whether what is under the pointer in an app's page can be scrolled.
        var room: McpAppScroll.Room = []
        /// Where the trackpad gesture under way goes, once it has moved.
        private var gestureToPage: Bool?
        var refusesDrags = false {
            didSet { if refusesDrags { unregisterDraggedTypes() } }
        }

        override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
            if !refusesDrags { super.registerForDraggedTypes(newTypes) }
        }

        override func scrollWheel(with event: NSEvent) {
            if letsScrollThrough, !goesToPage(event) {
                nextResponder?.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }

        private func goesToPage(_ event: NSEvent) -> Bool {
            let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
            // A mouse wheel: each turn by itself.
            if event.phase.isEmpty && event.momentumPhase.isEmpty {
                return McpAppScroll.goesToPage(dx: dx, dy: dy, room: room)
            }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { gestureToPage = nil }
            if gestureToPage == nil, dx != 0 || dy != 0 {
                gestureToPage = McpAppScroll.goesToPage(dx: dx, dy: dy, room: room)
            }
            return gestureToPage ?? false
        }

        override func keyDown(with event: NSEvent) {
            // Before the page gets the key, whatever it does with it.
            if event.keyCode == 53, let escape {
                escape()
                return
            }
            super.keyDown(with: event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // The page can't keep the user in full screen.
            if event.keyCode == 53, let escape, (window?.firstResponder as? NSView)?.isDescendant(of: self) == true {
                escape()
                return true
            }
            if event.modifierFlags.contains(.command), (window?.firstResponder as? NSView)?.isDescendant(of: self) == true,
               NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
            return super.performKeyEquivalent(with: event)
        }
    }

    static func ruleList(_ policy: SealedPolicy) async throws -> WKContentRuleList {
        let source = policy.contentRuleList
        let identifier = "cerea-sealed-" + String(Digest256.hex(of: Data(source.utf8)).prefix(16))
        return try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: source) { list, error in
                if let list {
                    continuation.resume(returning: list)
                } else {
                    continuation.resume(throwing: SetupFailure(description: "the content rules did not compile: \(error?.localizedDescription ?? "unknown")"))
                }
            }
        }
    }

    /// What a page answered about itself; `silent`: not in time, as one whose script never ends.
    enum Drawing: Equatable { case answered(Bool?), silent }

    /// Whether a diagram's page could draw it: nil while it is at it, or for a page that doesn't say.
    func drawn(within limit: TimeInterval) async -> Drawing {
        guard let webView else { return .answered(nil) }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            webView.evaluateJavaScript("window.__drawn") { value, _ in once.answer(.answered(value as? Bool)) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(limit, 0.5)))
                once.answer(.silent)
            }
        }
    }

    /// The first of the two that comes.
    @MainActor private final class Once {
        private var waiting: CheckedContinuation<Drawing, Never>?
        init(_ waiting: CheckedContinuation<Drawing, Never>) { self.waiting = waiting }
        func answer(_ drawing: Drawing) {
            waiting?.resume(returning: drawing)
            waiting = nil
        }
    }

    /// Where a deck stands, as its own numbers; nil for another page.
    func slide() async -> [Int]? {
        guard let webView else { return nil }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript("(function () { var at = window.__deck && window.__deck.getIndices(); return at ? [at.h, at.v || 0] : null })()") {
                value, _ in continuation.resume(returning: value as? [Int])
            }
        }
    }

    /// Shows a deck's slide once the deck is set up.
    func show(slide: [Int]) async {
        guard slide.count == 2 else { return }
        for _ in 0..<40 {
            guard let webView else { return }
            let script = "(function () { var d = window.__deck; if (!d || !d.isReady()) return false; d.slide(\(slide[0]), \(slide[1])); return true })()"
            let done = await withCheckedContinuation { continuation in
                webView.evaluateJavaScript(script) { value, _ in continuation.resume(returning: value as? Bool ?? false) }
            }
            if done { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// For a page that stands inside a document: turning the wheel over it moves the document.
    func letScrollThrough() { (webView as? PageView)?.letsScrollThrough = true }

    func load() {
        #if DEBUG
        asked = Date()
        #endif
        note("load, view \(webView.frame.size)")
        first = webView.load(URLRequest(url: Self.pageURL))
    }

    /// The web view goes too, and with it the page's scripts: its configuration holds this object.
    func close() {
        #if DEBUG
        if Self.latest === self { Self.latest = nil }
        #endif
        guard let webView else { return }
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
    }

    // MARK: Content

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == "page", url.path == Self.pageURL.path else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = policy.responseHeaders(mimeType: "text/html", length: page.count)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(page)
        urlSchemeTask.didFinish()
        note("served \(url.path), \(page.count) bytes")
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    // MARK: Refusals

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload { return .cancel }
        // The one load the app asked for; after it, nothing navigates.
        if !allowedFirstLoad, navigationAction.request.url == Self.pageURL, navigationAction.targetFrame?.isMainFrame == true {
            allowedFirstLoad = true
            return .allow
        }
        if SealedPolicy.isFrameDocument(navigationAction.request.url,
                                        isMainFrame: navigationAction.targetFrame?.isMainFrame) { return .allow }
        return isFragmentNavigation(navigationAction) ? .allow : .cancel
    }

    /// A move within the document that is already shown, which loads nothing.
    private func isFragmentNavigation(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType != .reload, let url = action.request.url, url.fragment != nil,
              let target = action.targetFrame else { return false }
        let base = String(url.absoluteString.prefix { $0 != "#" })
        return target.isMainFrame ? base == Self.pageURL.absoluteString : base == "about:srcdoc"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { note("didStartProvisionalNavigation") }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        note("didCommit")
        if navigation === first { committed = true }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        note("didFinish")
        if navigation === first { progress = .loaded }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail("didFail", navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail("didFailProvisionalNavigation", navigation, error)
    }

    private func fail(_ what: String, _ navigation: WKNavigation?, _ error: Error) {
        note("\(what): \(error)")
        // A navigation the page tried and was refused is not a failure of the page.
        if navigation === first { progress = .failed }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        note("webViewWebContentProcessDidTerminate")
        progress = .stopped
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    // Without this method WebKit asks the user. Dialogs and file pickers need no method: a
    // WKWebView on macOS shows none unless the app implements them.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    // MARK: The bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == PageLink.messageName {
            if let href = message.body as? String, let url = ExternalLink(href)?.url { linkClicked?(url) }
            return
        }
        if message.name == "mcpRoom" {
            if let bits = message.body as? Int { (webView as? PageView)?.room = McpAppScroll.Room(rawValue: bits) }
            return
        }
        if message.name == PageProblems.messageName {
            if let report = message.body as? String, problems.capture(report: report) { problemsChanged?(problems) }
            return
        }
        guard message.name == "mcp", let app, let text = message.body as? String else { return }
        app(text, message.frameInfo.isMainFrame)
    }

    /// Hands a message to an app's page.
    func post(_ message: String) {
        webView?.evaluateJavaScript(McpAppDocument.send(message), in: nil, in: Self.relayWorld, completionHandler: nil)
    }

    /// Whether turning the wheel over the page moves what it stands in.
    func setScrollThrough(_ on: Bool) { (webView as? PageView)?.letsScrollThrough = on }

    /// Escape while the page has the keyboard; nil leaves the key to the page.
    func onEscape(_ action: (@MainActor () -> Void)?) { (webView as? PageView)?.escape = action }
}
