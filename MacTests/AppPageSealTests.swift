import AppKit
import CereaCore
import WebKit
import XCTest

/// An app's page in the sealed web view: it speaks to the app as from a frame of its own, and only
/// that frame is heard.
@MainActor
final class AppPageSealTests: XCTestCase {
    func testThePagesFrameAndNoOtherIsHeard() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        // The page asks, is answered by its parent, and says so; a frame inside it speaks to the top.
        let page = """
        <script>
        window.addEventListener('message',function(e){
          if(e.source!==window.parent||!e.data||e.data.id!==1||!e.data.result) return;
          window.parent.postMessage({jsonrpc:'2.0',method:'answered',params:{own:window.parent!==window,
            handler:!!(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mcp)}},'*');
          var inner=document.createElement('iframe');
          inner.srcdoc="<script>window.top.postMessage({jsonrpc:'2.0',method:'from-inside'},'*')<\\/script>";
          document.body.appendChild(inner);
        });
        window.parent.postMessage({jsonrpc:'2.0',id:1,method:'ui/initialize',params:{}},'*');
        </script>
        """
        var heard: [String] = []
        var view: SealedWebView?
        let html = McpAppDocument.wrapper(page, contentSecurityPolicy: "default-src 'none'; script-src 'unsafe-inline'")
        view = try await SealedWebView.make(html: html, policy: SealedPolicy(kind: .mcpApp), app: { text, mainFrame in
            heard.append(text)
            if mainFrame, text.contains("ui/initialize") {
                view?.post(#"{"jsonrpc":"2.0","id":1,"result":{}}"#)
            }
        })
        let made = try XCTUnwrap(view)
        defer { made.close() }
        window.contentView?.addSubview(made.webView)
        made.load()
        for _ in 0..<200 where !heard.contains(where: { $0.contains("answered") }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(1))
        let answer = try XCTUnwrap(heard.first { $0.contains("answered") }, "no answer: \(heard)")
        XCTAssertTrue(answer.contains(#""own":true"#), answer)
        XCTAssertTrue(answer.contains(#""handler":false"#), answer)
        XCTAssertFalse(heard.contains { $0.contains("from-inside") || $0.contains("navigated") }, "\(heard)")
    }

    /// An app's page in a window, once it has spoken to the app.
    private func shown(_ page: String, in window: NSWindow, heard: @escaping @MainActor (String) -> Void) async throws -> SealedWebView {
        let html = McpAppDocument.wrapper(page, contentSecurityPolicy: "default-src 'none'; script-src 'unsafe-inline'")
        let made = try await SealedWebView.make(html: html, policy: SealedPolicy(kind: .mcpApp), app: { text, _ in heard(text) })
        window.contentView?.addSubview(made.webView)
        made.load()
        return made
    }

    private func aWindow() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private static let hello = "window.parent.postMessage({jsonrpc:'2.0',id:1,method:'ui/initialize',params:{}},'*');"

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testEscapeLeavesFullScreenWhateverThePageDoesWithTheKey() async throws {
        let window = aWindow()
        defer { window.close() }
        var heard: [String] = []
        let page = "<script>window.addEventListener('keydown',function(e){e.preventDefault();e.stopPropagation()},true);"
            + Self.hello + "</script>"
        let made = try await shown(page, in: window) { heard.append($0) }
        defer { made.close() }
        try await until { !heard.isEmpty }
        var left = 0
        made.onEscape { left += 1 }
        XCTAssertTrue(window.makeFirstResponder(made.webView))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        XCTAssertEqual(left, 1)
    }

    func testANormalPageLoadsOnceAndIsNotClosed() async throws {
        let window = aWindow()
        defer { window.close() }
        var heard: [String] = []
        let made = try await shown("<p>page</p><script>" + Self.hello + "</script>", in: window) { heard.append($0) }
        defer { made.close() }
        try await until { !heard.isEmpty && made.progress == .loaded }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(made.progress, .loaded)
        XCTAssertEqual(heard.filter { $0.contains("ui/initialize") }.count, 1, "\(heard)")
        XCTAssertFalse(heard.contains { $0.contains("navigated") || $0.contains("flood") }, "\(heard)")
    }

    func testAPageThatSendsTooMuchIsStoppedInTheWebView() async throws {
        let window = aWindow()
        defer { window.close() }
        var heard: [String] = []
        let page = "<script>for(var i=0;i<2000;i++) window.parent.postMessage({jsonrpc:'2.0',id:i,method:'ping'},'*');</script>"
        let made = try await shown(page, in: window) { heard.append($0) }
        defer { made.close() }
        try await until { heard.contains { $0.contains("flood") } }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(heard.filter { $0.contains("flood") }.count, 1)
        // The burst, what refills while they arrive, and the word that it was cut off.
        XCTAssertLessThan(heard.count, 600)
    }

    func testNothingCanBeDraggedOntoAnAppsPage() async throws {
        let window = aWindow()
        defer { window.close() }
        let other = try await SealedWebView.make(html: "", policy: SealedPolicy(kind: .artifact))
        defer { other.close() }
        XCTAssertFalse(other.webView.registeredDraggedTypes.isEmpty, "nothing is proven otherwise")
        var heard: [String] = []
        let made = try await shown("<script>" + Self.hello + "</script>", in: window) { heard.append($0) }
        defer { made.close() }
        try await until { !heard.isEmpty }
        XCTAssertEqual(made.webView.registeredDraggedTypes, [])
    }
}
