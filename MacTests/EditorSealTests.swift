import AppKit
import CereaCore
import WebKit
import XCTest

/// The formatted editor's page as the app shows it: a document goes in and comes back as it was
/// written, what is typed comes back, and a document made to run script or to call out does neither.
@MainActor
final class EditorSealTests: XCTestCase {
    private var window: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
        window.makeKeyAndOrderFront(nil)
    }

    override func tearDown() async throws {
        window.close()
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func isPending(_ message: EditorPage.Message) -> Bool {
        if case .pending(1, _) = message { return true }
        return false
    }

    /// The page with a document shown in it, and what it said.
    private final class Shown {
        var surface: EditorSurface!
        var said: [EditorPage.Message] = []
    }

    private func show(_ markdown: String) async throws -> Shown {
        let folder = try XCTUnwrap(EditorSurface.folder(in: Bundle(for: Self.self)), "the editor's page is not in the bundle")
        let shown = Shown()
        let surface = try await EditorSurface.make(folder: folder)
        shown.surface = surface
        surface.message = { [weak shown] in shown?.said.append($0) }
        window.contentView?.addSubview(surface.webView)
        surface.webView.load(URLRequest(url: EditorSurface.pageURL))
        for _ in 0..<200 where !surface.loaded { try await pause(0.1) }
        XCTAssertTrue(surface.loaded, "the page's script did not run")
        surface.open(doc: 1, markdown: markdown, labels: ["headings": [String](), "diagramError": "{reason}",
                                                          "pictureNotLoaded": "no"],
                     readOnly: false, upload: false)
        for _ in 0..<200 where !shown.said.contains(.ready(doc: 1)) { try await pause(0.1) }
        XCTAssertTrue(shown.said.contains(.ready(doc: 1)), "\(shown.said)")
        return shown
    }

    func testADocumentComesBackAsWrittenAndTypingChangesItsPlaceOnly() async throws {
        let markdown = "---\ntitle: kept\n---\n\nSetext\n======\n\n* one\n* two\n\n```mermaid\ngraph TD\n  A-->B\n```\n\n$$\nx^2\n$$\n"
        let shown = try await show(markdown)
        try await pause(1)
        let untouched = await shown.surface.flush()
        XCTAssertEqual(untouched?.markdown, markdown)
        XCTAssertFalse(shown.said.contains(where: Self.isPending), "opening it changed it")
        // The diagrams' library is a second file, loaded from the page's own scheme.
        var drawn = false
        for _ in 0..<150 where !drawn {
            try await pause(0.1)
            drawn = try await shown.surface.webView.evaluateJavaScript("!!document.querySelector('.preview svg')") as? Bool == true
        }
        XCTAssertTrue(drawn, "the diagram was not drawn")
        _ = try await shown.surface.webView.evaluateJavaScript("""
            (function () {
              var p = Array.from(document.querySelectorAll('.ProseMirror li p')).pop();
              var range = document.createRange(); range.selectNodeContents(p); range.collapse(false);
              document.querySelector('.ProseMirror').focus();
              getSelection().removeAllRanges(); getSelection().addRange(range);
              return document.execCommand('insertText', false, ' typed');
            })()
            """)
        // At once, without waiting for the pause after typing.
        try await pause(0.05)
        let typed = await shown.surface.flush()
        XCTAssertEqual(typed?.markdown, markdown.replacingOccurrences(of: "* two\n", with: "* two typed\n"))
        XCTAssertTrue(shown.said.contains(where: Self.isPending))
        shown.surface.close()
    }

    func testADocumentRunsNoScriptAndReachesNothing() async throws {
        let listener = try LeakListener(host: "127.0.0.1")
        let at = "http://127.0.0.1:\(listener.tcpPort)"
        // An ordinary web view reaches the listener with such a page, or this proves nothing.
        let control = WKWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(control)
        control.loadHTMLString("<img src=\"\(at)/control.png\">", baseURL: nil)
        for _ in 0..<50 where listener.connections == 0 { try await pause(0.1) }
        XCTAssertGreaterThan(listener.connections, 0)
        control.removeFromSuperview()
        let before = listener.connections
        let markdown = """
        <script>window.__ran = 1</script>

        <img src="\(at)/html.png" onerror="window.__ran = 2"> <iframe src="\(at)/frame"></iframe>

        <link rel="preconnect" href="\(at)">

        ![image](\(at)/image.png) [script](javascript:window.__ran=3) [link](\(at)/link)

        ![block](\(at)/block.png)

        ```mermaid
        flowchart TD
          A@{ img: "\(at)/diagram.png", label: "x" }
          click A "\(at)/clicked"
        ```

        $\\includegraphics{\(at)/math.png} \\href{\(at)/href}{h}$
        """
        let shown = try await show(markdown)
        try await pause(3)
        _ = try await shown.surface.webView.evaluateJavaScript("""
            document.querySelectorAll('.ProseMirror a, .preview a').forEach(function (a) { a.click(); }); true
            """)
        try await pause(1)
        let ran = try await shown.surface.webView.evaluateJavaScript("typeof window.__ran") as? String
        XCTAssertEqual(ran, "undefined")
        XCTAssertEqual(listener.connections - before, 0)
        XCTAssertEqual(listener.datagrams, 0)
        let written = await shown.surface.flush()
        XCTAssertEqual(written?.markdown, markdown)
        shown.surface.close()
        await Task.detached { listener.stop() }.value
    }
}
