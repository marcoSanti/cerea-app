import CereaCore
import Foundation
import WebKit

/// Reads one small page through a hidden web view, so discovery uses the same networking and the same
/// certificate rules as the window itself, and sees redirects the way the window will. Nothing it
/// receives is kept: its data store is not persistent.
@MainActor
final class WebFetcher: NSObject, WKNavigationDelegate {
    struct Fetched { let status: Int; let finalURL: URL; let text: String }

    private let web: WKWebView
    private var cont: CheckedContinuation<Fetched, Error>?
    private var status = 0
    private var timeout: Task<Void, Never>?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        web.navigationDelegate = self
    }

    func fetch(_ url: URL) async throws -> Fetched {
        try await withCheckedThrowingContinuation { c in
            cont = c
            timeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                self?.finish(.failure(ServerError("timeout")))
            }
            web.load(URLRequest(url: url))
        }
    }

    private func finish(_ r: Result<Fetched, Error>) {
        guard let c = cont else { return }
        cont = nil; timeout?.cancel(); web.stopLoading()
        c.resume(with: r)
    }

    func webView(_ w: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse { status = http.statusCode }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard let url = w.url else { return finish(.failure(ServerError("no page"))) }
        w.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] v, _ in
            guard let self else { return }
            self.finish(.success(Fetched(status: self.status, finalURL: url, text: (v as? String) ?? "")))
        }
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        finish(.failure(e))
    }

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
            finish(.failure(UntrustedCertificate(hostKey: CertPins.hostKey(ps.host, ps.port), fingerprint: fp)))
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
