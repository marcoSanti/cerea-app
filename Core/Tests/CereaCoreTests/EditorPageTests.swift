import XCTest
@testable import CereaCore

final class EditorPageTests: XCTestCase {
    private func asset(_ address: String) -> EditorPage.Asset? { EditorPage.asset(URL(string: address)!) }

    func testOnlyTheEditorsFilesAndPicturesAreServed() {
        XCTAssertEqual(asset("cerea-sealed://page/index.html"), .file(path: "index.html", mimeType: "text/html"))
        XCTAssertEqual(asset("cerea-sealed://page/mermaid.js"), .file(path: "mermaid.js", mimeType: "text/javascript"))
        XCTAssertEqual(asset("cerea-sealed://page/fonts/KaTeX_Main-Regular.woff2"),
                       .file(path: "fonts/KaTeX_Main-Regular.woff2", mimeType: "font/woff2"))
        let hash = String(repeating: "a1", count: 32)
        XCTAssertEqual(asset("cerea-sealed://page/picture/\(hash)"), .picture(sha256: hash))
        for refused in ["cerea-sealed://page/LICENSES.txt", "cerea-sealed://page/", "cerea-sealed://other/index.html",
                        "https://page/index.html", "file:///etc/passwd", "cerea-sealed://page/fonts/../editor.js",
                        "cerea-sealed://page/fonts/%2E%2E%2Fsecret.woff2", "cerea-sealed://page/picture/\(hash)0",
                        "cerea-sealed://page/picture/\(hash.uppercased())", "cerea-sealed://page/picture/..",
                        "cerea-sealed://page/editor.js?x=1", "cerea-sealed://page//editor.js"] {
            XCTAssertNil(asset(refused), refused)
        }
    }

    func testMessagesAreTypedAndBounded() {
        typealias Message = EditorPage.Message
        XCTAssertEqual(Message(["type": "loaded"]), .loaded)
        XCTAssertEqual(Message(["type": "changed", "doc": 2, "seq": 3, "markdown": "# a"]), .changed(doc: 2, seq: 3, markdown: "# a"))
        XCTAssertEqual(Message(["type": "pending", "doc": 2, "seq": 4]), .pending(doc: 2, seq: 4))
        XCTAssertEqual(Message(["type": "openFailed", "doc": 2]), .openFailed(doc: 2))
        XCTAssertEqual(Message(["type": "changed", "doc": 1, "seq": 1, "markdown": String(repeating: "x", count: 4_000_001)]),
                       .tooLong(doc: 1, seq: 1))
        XCTAssertEqual(Message(["type": "link", "href": "https://example.com/"]), .link("https://example.com/"))
        XCTAssertEqual(Message(["type": "pictureProblem", "problem": "too_large"]), .pictureProblem(.tooLarge))
        XCTAssertEqual(Message(["type": "error", "message": String(repeating: "x", count: 900)]),
                       .error(String(repeating: "x", count: 500)))
        let data = Data([1, 2, 3])
        XCTAssertEqual(Message(["type": "picture", "id": 1, "name": "../../a/b\u{0}.png", "data": data.base64EncodedString()]),
                       .picture(id: 1, name: "b.png", data: data))
        XCTAssertEqual(Message(["type": "picture", "id": 1, "name": "..", "data": ""]),
                       .picture(id: 1, name: "picture", data: Data()))
        let refused: [Any] = [
            "loaded", ["type": "run"], ["type": "changed", "markdown": "a"], ["type": "changed", "doc": 1, "seq": 1, "markdown": 3],
            ["type": "changed", "doc": 1, "markdown": "a"], ["type": "pending", "doc": 1],
            ["type": "link", "href": String(repeating: "x", count: 5_000)],
            ["type": "picture", "id": 1, "name": "a", "data": "not base64!"],
            ["type": "picture", "id": 1, "name": "a", "data": String(repeating: "A", count: 42_000_000)],
        ]
        for body in refused { XCTAssertNil(Message(body), "\(String(describing: body).prefix(80))") }
    }

    func testTheTextThatChangedElsewhereIsNotWrittenOver() {
        var sync = EditorPage.Sync()
        let first = sync.give("one")
        XCTAssertFalse(sync.changedElsewhere("one"))
        XCTAssertNil(sync.take(doc: first, markdown: "one", over: "one"))
        XCTAssertEqual(sync.take(doc: first, markdown: "one!", over: "one"), "one!")
        XCTAssertFalse(sync.changedElsewhere("one!"))
        // Another version took the text's place: what the page still says about the old one is dropped.
        XCTAssertTrue(sync.changedElsewhere("theirs"))
        XCTAssertNil(sync.take(doc: first, markdown: "one!!", over: "theirs"))
        let second = sync.give("theirs")
        XCTAssertNil(sync.take(doc: first, markdown: "one!!", over: "theirs"))
        XCTAssertEqual(sync.take(doc: second, markdown: "theirs.", over: "theirs"), "theirs.")
    }

    func testWhatIsOlderThanWhatWasHeardIsNotHeard() {
        var sync = EditorPage.Sync()
        let first = sync.give("one")
        XCTAssertTrue(sync.hears(doc: first, seq: 1))
        XCTAssertTrue(sync.hears(doc: first, seq: 3))
        // An answer to a question that was asked before the newer words were said.
        XCTAssertFalse(sync.hears(doc: first, seq: 2))
        XCTAssertTrue(sync.hears(doc: first, seq: 3), "the same text, posted and answered")
        let second = sync.give("two")
        XCTAssertFalse(sync.hears(doc: first, seq: 9))
        XCTAssertTrue(sync.hears(doc: second, seq: 4))
    }

    func testTheEditorsPolicyGivesNothingAway() {
        let policy = SealedPolicy(kind: .editor)
        let csp = policy.contentSecurityPolicy
        XCTAssertEqual(csp, SealedPolicy.editorPolicy)
        for part in ["default-src 'none'", "script-src cerea-sealed:;", "connect-src 'none'", "form-action 'none'",
                     "sandbox allow-scripts"] {
            XCTAssertTrue(csp.contains(part), part)
        }
        for never in ["unsafe-eval", "https:", "http:", "allow-same-origin", "blob:"] {
            XCTAssertFalse(csp.contains(never), never)
        }
        XCTAssertEqual(policy.networkHostAllowList, [])
        XCTAssertEqual(policy.declaredHosts, [])
        XCTAssertEqual(policy.responseHeaders(mimeType: "font/woff2", length: 1)["Access-Control-Allow-Origin"], "*")
        XCTAssertNil(SealedPolicy(kind: .artifact).responseHeaders(mimeType: "text/html", length: 1)["Access-Control-Allow-Origin"])
    }
}
