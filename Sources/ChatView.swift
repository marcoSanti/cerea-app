import SwiftUI
import WebKit

struct CereaWebView: UIViewRepresentable {
    let server: Server
    var path = ""                       // appended to the server address, e.g. "/conversation/<id>"
    var onFinish: (() -> Void)? = nil   // called after each page load (the sign-in watches it)

    static func clearData(keepingPins: Bool = false) async {
        if !keepingPins { CertPins.clear() }
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
    }

    func makeCoordinator() -> Coordinator { let c = Coordinator(server); c.onFinish = onFinish; return c }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()          // sign-in persists across launches
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = true
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.reload(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh
        context.coordinator.web = web
        web.load(URLRequest(url: path.isEmpty ? server.address : URL(string: server.address.absoluteString + path) ?? server.address))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let server: Server
        weak var web: WKWebView?
        var onFinish: (() -> Void)?
        init(_ s: Server) { server = s }

        @objc func reload(_ r: UIRefreshControl) { web?.reload(); r.endRefreshing() }

        private func allowed(_ url: URL) -> Bool {
            if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" { return true }
            guard let host = url.host else { return false }
            let secure = url.scheme == "https" || Discovery.isLoopback(host)
            return secure && server.allowsHost(host)
        }

        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            #if DEBUG
            print("NAV decide", url.absoluteString.prefix(120), "allowed=\(allowed(url))", "type=\(action.navigationType.rawValue)")
            #endif
            if allowed(url) { return decisionHandler(.allow) }
            // Anything else (links out of a chat) opens in Safari, never in the Cerea window.
            if action.navigationType == .linkActivated || action.targetFrame == nil,
               ["http", "https", "mailto", "tel"].contains(url.scheme ?? "") {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        // target=_blank and window.open: stay in the window when allowed, else Safari.
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if allowed(url) { w.load(action.request) } else { UIApplication.shared.open(url) }
            }
            return nil
        }

        func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin,
                     initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(o.host == server.address.host ? .prompt : .deny)
        }

        // JS dialogs
        func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            present(UIAlertController(title: nil, message: m, preferredStyle: .alert)) { a in
                a.addAction(.init(title: "OK", style: .default) { _ in completionHandler() })
            }
        }
        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            present(UIAlertController(title: nil, message: m, preferredStyle: .alert)) { a in
                a.addAction(.init(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
                a.addAction(.init(title: "OK", style: .default) { _ in completionHandler(true) })
            }
        }

        private func present(_ a: UIAlertController, _ setup: (UIAlertController) -> Void) {
            setup(a)
            let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
            var top = root; while let p = top?.presentedViewController { top = p }
            top?.present(a, animated: true)
        }

        // A self-signed certificate the user pinned is accepted; a new one asks first (server and sign-in hosts only).
        func webView(_ w: WKWebView, didReceive ch: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let ps = ch.protectionSpace
            print("NAV challenge", ps.authenticationMethod, ps.host, ps.port)
            guard ps.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = ps.serverTrust else {
                return completionHandler(.performDefaultHandling, nil)
            }
            let v = CertPins.evaluate(trust, host: ps.host, port: ps.port)
            print("NAV verdict", v)
            switch v {
            case .useDefault: completionHandler(.performDefaultHandling, nil)
            case .accept: completionHandler(.useCredential, URLCredential(trust: trust))
            case .reject: completionHandler(.cancelAuthenticationChallenge, nil)
            case .untrusted(let fp):
                guard server.allowsHost(ps.host) else { return completionHandler(.cancelAuthenticationChallenge, nil) }
                let key = CertPins.hostKey(ps.host, ps.port)
                present(UIAlertController(title: "Certificate not trusted or changed", message: "\(key)\n\n\(fp)", preferredStyle: .alert)) { a in
                    a.addAction(.init(title: "Cancel", style: .cancel) { _ in completionHandler(.cancelAuthenticationChallenge, nil) })
                    a.addAction(.init(title: "Trust", style: .default) { _ in
                        CertPins.pin(key, fp); completionHandler(.useCredential, URLCredential(trust: trust))
                    })
                }
            }
        }

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { print("NAV finished", w.url?.absoluteString.prefix(120) ?? "nil"); onFinish?() }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { print("NAV fail", e) }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
            print("NAV provisional fail", e)
            let ns = e as NSError
            let why = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))".replacingOccurrences(of: "<", with: "&lt;")
            let html = "<meta name=viewport content='width=device-width'><body style='font:17px -apple-system;text-align:center;margin:30vh 24px 0;color:#666'><p>Cerea could not be reached.</p><p style='font-size:14px'>\(why)</p><p style='font-size:14px'>\(server.address.absoluteString)</p><p><a href='\(server.address.absoluteString)'>Try again</a></p>"
            w.loadHTMLString(html, baseURL: server.address)
        }
    }
}
