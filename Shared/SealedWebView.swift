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
    var progressChanged: (@MainActor (Progress) -> Void)?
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
    private let bridge: MCPAppBridge?

    private init(policy: SealedPolicy, page: Data, bridge: MCPAppBridge?) {
        self.policy = policy
        self.page = page
        self.bridge = bridge
    }

    struct SetupFailure: Error, CustomStringConvertible { let description: String }

    static func make(html: String, policy: SealedPolicy, bridge: MCPAppBridge? = nil,
                     frame: NSRect = NSRect(x: 0, y: 0, width: 420, height: 320)) async throws -> SealedWebView {
        let view = SealedWebView(policy: policy, page: Data(html.utf8), bridge: bridge)

        let configuration = WKWebViewConfiguration()
        // Never set a proxy on the default store: it would stay there for the whole app.
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(view, forURLScheme: SealedPolicy.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.userContentController.add(try await ruleList(policy))
        // A proxy nothing can connect to (a multicast address refuses TCP), with no way round it.
        // Connections to this computer's own addresses do not go through it. Declared hosts would
        // need `excludedDomains`; none are declared so far.
        var proxy = ProxyConfiguration(httpCONNECTProxy: NWEndpoint.hostPort(host: "224.0.0.1", port: 9))
        proxy.allowFailover = false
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
        if bridge != nil {
            // The page talks to "its parent", which is itself. Only a script in a separate content
            // world, which the page cannot reach, forwards to the app.
            let world = WKContentWorld.world(name: "CereaBridge")
            configuration.userContentController.add(view, contentWorld: world, name: "mcp")
            let forward = """
            window.addEventListener('message', function(e){
              var m = e.data;
              if (m && m.jsonrpc === '2.0' && typeof m.method === 'string') {
                window.webkit.messageHandlers.mcp.postMessage(JSON.stringify(m));
              }
            });
            """
            configuration.userContentController.addUserScript(
                WKUserScript(source: forward, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }

        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.navigationDelegate = view
        webView.uiDelegate = view
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        view.webView = webView
        #if DEBUG
        latest = view
        #endif
        return view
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

    func load() {
        #if DEBUG
        asked = Date()
        #endif
        note("load, view \(webView.frame.size)")
        first = webView.load(URLRequest(url: Self.pageURL))
    }

    func close() {
        #if DEBUG
        if Self.latest === self { Self.latest = nil }
        #endif
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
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
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { note("didCommit") }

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
        guard message.name == "mcp", message.frameInfo.isMainFrame, let bridge, let text = message.body as? String else { return }
        switch bridge.handle(text) {
        case .reply(let reply):
            send(reply)
        case .callTool(let id, _, _):
            // The app runs no tools for a page.
            send(MCPAppBridge.failure(id, code: -32602, message: "Unknown tool"))
        case .ignore:
            break
        }
    }

    private func send(_ reply: String) {
        webView.evaluateJavaScript("window.postMessage(JSON.parse(\(SealedDocuments.scriptString(reply))), '*'); 0",
                                   completionHandler: nil)
    }
}
