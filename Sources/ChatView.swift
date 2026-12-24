import CereaCore
import SwiftUI
import WebKit

@MainActor
struct CereaWebView {
    let server: Server
    var path = ""                       // appended to the server address, e.g. "/conversation/<id>"
    var signingIn = false               // may pass through other https hosts, see `navigation(to:)`
    var onPage: ((URL?) -> Void)? = nil // the page now on screen
    var learnServer: (() async -> Server?)? = nil   // asks for the sign-in host behind a portal
    var onFinish: (() -> Void)? = nil   // called after each page load (the sign-in watches it)

    static func clearData(keepingPins: Bool = false) async {
        if !keepingPins { CertPins.clear() }
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
    }

    func makeCoordinator() -> Coordinator {
        let c = Coordinator(server, signingIn: signingIn); c.onFinish = onFinish; c.onPage = onPage; c.learnServer = learnServer; return c
    }

    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()          // sign-in persists across launches
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        web.allowsBackForwardNavigationGestures = true
        #if DEBUG
        web.isInspectable = true
        #endif
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        let refresh = UIRefreshControl()
        refresh.addTarget(coordinator, action: #selector(Coordinator.reload(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh
        coordinator.web = web
        web.load(URLRequest(url: path.isEmpty ? server.address : URL(string: server.address.absoluteString + path) ?? server.address))
        return web
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var server: Server
        var learnServer: (() async -> Server?)?
        private var refusedHost: String?    // its certificate could not be offered for trust
        weak var web: WKWebView?
        var onFinish: (() -> Void)?
        let signingIn: Bool
        var onPage: ((URL?) -> Void)?
        private var shownHost: String?      // of the committed page, not of one still loading
        private var loading = false         // a main-frame navigation has started and not committed
        init(_ s: Server, signingIn: Bool) { server = s; self.signingIn = signingIn }

        @objc func reload(_ r: UIRefreshControl) { web?.reload(); r.endRefreshing() }

        private func verdict(for url: URL, _ action: WKNavigationAction, newWindow: Bool) -> NavigationVerdict {
            let kind = NavigationKind.of(newWindow: newWindow, linkActivated: action.navigationType == .linkActivated,
                                         redirecting: loading && action.targetFrame?.isMainFrame == true)
            return server.navigation(to: url, signingIn: signingIn, kind: kind, shownHost: shownHost)
        }

        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            let verdict = verdict(for: url, action, newWindow: action.targetFrame == nil)
            debugLog("NAV decide \(loggable(url)) \(verdict)")
            if verdict == .allow { return decisionHandler(.allow) }
            // Anything else (links out of a chat) opens in the browser, never in the Cerea window.
            if verdict == .openOutside { openOutside(url) }
            decisionHandler(.cancel)
        }

        // target=_blank and window.open: stay in the window when allowed, else the browser.
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                switch verdict(for: url, action, newWindow: true) {
                case .allow: w.load(action.request)
                case .openOutside: openOutside(url)
                case .cancel: break
                }
            }
            return nil
        }

        func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { loading = true }

        func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
            loading = false
            shownHost = w.url?.host
            onPage?(w.url)
        }

        func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin,
                     initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            decisionHandler(o.host == server.address.host ? .prompt : .deny)
        }

        // JS dialogs
        func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                     completionHandler: @escaping @MainActor @Sendable () -> Void) {
            ask(nil, m, confirm: "OK", cancel: nil) { _ in completionHandler() }
        }
        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                     completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
            ask(nil, m, confirm: "OK", cancel: "Cancel", completionHandler)
        }

        private func ask(_ title: String?, _ message: String, confirm: String, cancel: String?, _ done: @escaping @MainActor (Bool) -> Void) {
            let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
            if let cancel { a.addAction(.init(title: cancel, style: .cancel) { _ in done(false) }) }
            a.addAction(.init(title: confirm, style: .default) { _ in done(true) })
            let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
            var top = root; while let p = top?.presentedViewController { top = p }
            top?.present(a, animated: true)
        }


        // A self-signed certificate the user pinned is accepted; a new one asks first (server and sign-in hosts only).
        func webView(_ w: WKWebView, didReceive ch: URLAuthenticationChallenge,
                     completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let ps = ch.protectionSpace
            guard ps.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = ps.serverTrust else {
                return completionHandler(.performDefaultHandling, nil)
            }
            switch CertPins.evaluate(trust, host: ps.host, port: ps.port) {
            case .useDefault: completionHandler(.performDefaultHandling, nil)
            case .accept: completionHandler(.useCredential, URLCredential(trust: trust))
            case .reject: completionHandler(.cancelAuthenticationChallenge, nil)
            case .untrusted(let fp):
                let host = ps.host, key = CertPins.hostKey(ps.host, ps.port)
                let offer = { @MainActor [weak self] () -> Void in
                    guard let self, self.server.allowsHost(host) else {
                        self?.refusedHost = host
                        return completionHandler(.cancelAuthenticationChallenge, nil)
                    }
                    self.ask("Certificate not trusted or changed", "\(key)\n\n\(fp)", confirm: "Trust", cancel: "Cancel") { yes in
                        guard yes else { return completionHandler(.cancelAuthenticationChallenge, nil) }
                        CertPins.pin(key, fp); completionHandler(.useCredential, URLCredential(trust: trust))
                    }
                }
                // Behind a portal the provider's host is not known yet: ask Cerea for it first.
                guard !server.allowsHost(host), signingIn, let learnServer else { return offer() }
                Task { @MainActor [weak self] in
                    if let learnt = await learnServer() { self?.server = learnt }
                    offer()
                }
            }
        }

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { onFinish?() }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
            loading = false
            debugLog("NAV fail \(loggable(e))")
        }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
            loading = false
            debugLog("NAV provisional fail \(loggable(e))")
            let ns = e as NSError
            var why = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
            if let host = refusedHost, (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host == host {
                why = "The certificate of \(host) is not issued by a trusted authority. The app only offers to trust your Cerea and its sign-in host. Install that certificate's authority on this device."
                refusedHost = nil
            }
            why = why.replacingOccurrences(of: "<", with: "&lt;")
            let html = "<meta name=viewport content='width=device-width'><body style='font:17px -apple-system;text-align:center;margin:30vh 24px 0;color:#666'><p>Cerea could not be reached.</p><p style='font-size:14px'>\(why)</p><p style='font-size:14px'>\(server.address.absoluteString)</p><p><a href='\(server.address.absoluteString)'>Try again</a></p>"
            w.loadHTMLString(html, baseURL: server.address)
        }
    }
}

extension CereaWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.server = server }
}
