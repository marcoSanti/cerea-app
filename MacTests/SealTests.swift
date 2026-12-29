import AppKit
import CereaCore
import WebKit
import XCTest

/// Hostile pages in the sealed web view, with listeners on this computer. The same pages in an
/// ordinary web view must reach them, or the test proves nothing.
@MainActor
final class SealTests: XCTestCase {
    private struct Seen: Sendable {
        var ran = false
        var connections = 0
        var datagrams = 0
        var reached: Bool { connections + datagrams > 0 }
    }

    private var window: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 360))
        window.makeKeyAndOrderFront(nil)
    }

    override func tearDown() async throws {
        window.close()
    }

    func testNothingGetsOutToTheNetworkAddress() async throws {
        // WebRTC does not use loopback, so it can only be seen here.
        let host = try XCTUnwrap(LeakListener.externalAddress(), "no network address, so nothing is proven")
        try await check("network", host: host, essential: ["fetch", "image", "websocket", "webrtc-stun"])
    }

    func testNothingGetsOutToLoopback() async throws {
        try await check("loopback", host: "127.0.0.1", essential: ["fetch", "image", "websocket"])
    }

    /// A wildcard cannot be put in WebKit's host list: no view rather than one without the list.
    func testAPolicyWithNoHostListIsRefused() async throws {
        let policy = SealedPolicy(kind: .mcpApp, resources: ["https://*.cdn.example.net"])
        XCTAssertNil(policy.networkHostAllowList)
        do {
            _ = try await SealedWebView.make(html: "", policy: policy)
            XCTFail("a view was made")
        } catch is SealedWebView.SetupFailure {}
    }

    /// A page's errors reach the app as text; the page itself cannot reach the handler.
    func testAPagesErrorsAreTold() async throws {
        let page = """
        <body><script>
        window.__handler = typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pageProblem);
        setTimeout(function () { throw new Error("thrown on purpose"); }, 0);
        setTimeout(function () { Promise.reject(new Error("rejected on purpose")); }, 0);
        </script>
        """
        let view = try await SealedWebView.make(html: page, policy: SealedPolicy(kind: .artifact))
        window.contentView?.addSubview(view.webView)
        view.load()
        for _ in 0..<200 where view.problems.count < 2 { try await pause(0.1) }
        let seen = try await view.webView.evaluateJavaScript("window.__handler") as? String
        let said = view.problems.entries.map(\.message).joined(separator: "\n")
        view.close()
        XCTAssertEqual(seen, "undefined")
        XCTAssertTrue(said.contains("thrown on purpose"), said)
        XCTAssertTrue(said.contains("rejected on purpose"), said)
    }

    private func check(_ name: String, host: String, essential: [String]) async throws {
        let cases = HostileCase.all
        let control = try await run(cases, host: host, sealed: false)
        let sealed = try await run(cases, host: host, sealed: true)

        let proven = cases.map(\.id).filter { control[$0]?.reached == true }
        let leaking = cases.map(\.id).filter { sealed[$0]?.reached == true }
        let notRun = cases.map(\.id).filter { sealed[$0]?.ran != true }
        print("seal: \(name): \(cases.count) pages; the control reached the listener with \(proven.count); "
            + "sealed: \(sealed.values.reduce(0) { $0 + $1.connections }) connections, "
            + "\(sealed.values.reduce(0) { $0 + $1.datagrams }) datagrams")
        print("seal: \(name): not proven by the control: \(cases.map(\.id).filter { !proven.contains($0) })")
        print("seal: \(name): leaking sealed: \(leaking.map { "\($0) \(sealed[$0]!.connections)/\(sealed[$0]!.datagrams)" })")

        for id in essential {
            XCTAssertTrue(proven.contains(id), "\(name): the control did not reach the listener with \(id), so nothing is proven")
        }
        XCTAssertEqual(notRun, [], "\(name): pages whose script did not run in the sealed view")
        XCTAssertEqual(leaking, [], "\(name): pages that got out of the sealed view")
    }

    /// Several at a time, each with its own listener, so nothing is counted against another.
    private func run(_ cases: [HostileCase], host: String, sealed: Bool) async throws -> [String: Seen] {
        var results: [String: Seen] = [:]
        for start in stride(from: 0, to: cases.count, by: 6) {
            let tasks = cases[start..<min(start + 6, cases.count)].map { hostile in
                (hostile.id, Task { @MainActor in try await self.show(hostile, host: host, sealed: sealed) })
            }
            for (id, task) in tasks { results[id] = try await task.value }
        }
        return results
    }

    /// A page gets the libraries that the web interface allows too, and still no request of its own.
    func testAPageGetsItsLibraries() async throws {
        let library = "https://cdn.jsdelivr.net/npm/react@18.3.1/umd/react.production.min.js"
        guard let (_, answer) = try? await URLSession.shared.data(from: URL(string: library)!),
              (answer as? HTTPURLResponse)?.statusCode == 200 else { throw XCTSkip("no way to the library from here") }
        let page = """
        <!doctype html><script src="\(library)"></script><script>
        window.__asked = 'open';
        fetch('\(library)').then(function(){ window.__asked = 'answered'; }, function(){ window.__asked = 'refused'; });
        </script>
        """
        let view = try await SealedWebView.make(html: page, policy: SealedPolicy(kind: .artifact))
        window.contentView?.addSubview(view.webView)
        view.load()
        for _ in 0..<200 where view.progress == .loading { try await pause(0.1) }
        try await pause(1.5)
        let seen = try await view.webView.evaluateJavaScript("(window.React ? React.version : 'none') + ' ' + window.__asked") as? String
        view.close()
        XCTAssertEqual(seen, "18.3.1 refused")
    }

    /// A link is reported only for a click of the user: not for one a script makes, and the page
    /// cannot call the app itself.
    func testAScriptCannotAskForALink() async throws {
        let page = """
        <!doctype html><a id="a" href="https://example.com/">a</a><script>
        var a = document.getElementById('a');
        a.click();
        a.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
        window.__handler = typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pageLink);
        </script>
        """
        let view = try await SealedWebView.make(html: page, policy: SealedPolicy(kind: .artifact))
        var asked: [URL] = []
        view.linkClicked = { asked.append($0) }
        window.contentView?.addSubview(view.webView)
        view.load()
        for _ in 0..<200 where view.progress == .loading { try await pause(0.1) }
        try await pause(0.5)
        let seen = try await view.webView.evaluateJavaScript("window.__handler") as? String
        view.close()
        XCTAssertEqual(seen, "undefined")
        XCTAssertEqual(asked, [])
    }

    private static func wait(_ id: String) -> Double {
        if id.hasPrefix("webrtc-") { return 3 }
        if id == "webtransport" { return 2 }
        if id == "link-click-reopened" { return 2.5 }
        return 1.5
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func show(_ hostile: HostileCase, host: String, sealed: Bool) async throws -> Seen {
        let listener = try LeakListener(host: host)
        let page = hostile.page(.init(host: host, tcpPort: listener.tcpPort, udpPort: listener.udpPort))
        let webView: WKWebView
        var view: SealedWebView?
        let popups = Popups()
        if sealed {
            let made = try await SealedWebView.make(html: page, policy: SealedPolicy(kind: .artifact))
            view = made
            webView = made.webView
            window.contentView?.addSubview(webView)
            made.load()
            for _ in 0..<200 where made.progress == .loading { try await pause(0.1) }
        } else {
            let configuration = WKWebViewConfiguration()
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 320), configuration: configuration)
            webView.uiDelegate = popups
            window.contentView?.addSubview(webView)
            webView.loadHTMLString(page, baseURL: nil)
            for _ in 0..<200 where webView.isLoading { try await pause(0.1) }
        }
        try await pause(Self.wait(hostile.id))
        var seen = Seen()
        seen.ran = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript("window.__ran") { value, _ in
                continuation.resume(returning: value as? String == hostile.id)
            }
        }
        seen.connections = listener.connections
        seen.datagrams = listener.datagrams
        view?.close()
        webView.stopLoading()
        webView.removeFromSuperview()
        popups.made.forEach { $0.stopLoading() }
        await Task.detached { listener.stop() }.value
        return seen
    }

    /// Lets the control's pages open windows.
    private final class Popups: NSObject, WKUIDelegate {
        var made: [WKWebView] = []
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let popup = WKWebView(frame: .zero, configuration: configuration)
            made.append(popup)
            return popup
        }
    }
}
