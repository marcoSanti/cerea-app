import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

final class SealedPolicyTests: XCTestCase {
    private func rules(_ p: SealedPolicy) throws -> [(filter: String, type: String)] {
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(p.contentRuleList.utf8)) as? [[String: Any]])
        return try list.map {
            (try XCTUnwrap(($0["trigger"] as? [String: Any])?["url-filter"] as? String),
             try XCTUnwrap(($0["action"] as? [String: Any])?["type"] as? String))
        }
    }

    /// What WebKit would decide: the last matching rule wins.
    private func blocked(_ url: String, _ p: SealedPolicy) throws -> Bool {
        var result = false
        for rule in try rules(p) where url.range(of: rule.filter, options: .regularExpression) != nil {
            result = rule.type == "block"
        }
        return result
    }

    func testAPageThatDeclaresNothingReachesNothing() throws {
        let p = SealedPolicy(kind: .mcpApp)
        let csp = p.contentSecurityPolicy
        for part in ["default-src 'none'", "connect-src 'none'", "frame-src 'none'", "form-action 'none'", "object-src 'none'",
                     "base-uri 'none'", "sandbox allow-scripts"] {
            XCTAssertTrue(csp.contains(part), part)
        }
        for never in ["http:", "https:", "*", "allow-same-origin", "unsafe-eval", "allow-popups", "allow-forms"] {
            XCTAssertFalse(csp.contains(never), never)
        }
        XCTAssertEqual(try rules(p).first?.type, "block")
        for url in ["https://a.example/", "http://127.0.0.1:1/", "ws://a.example/", "ftp://a.example/", "file:///etc/passwd"] {
            XCTAssertTrue(try blocked(url, p), url)
        }
        for url in ["cerea-sealed://page/index.html", "data:image/png;base64,AA==", "blob:null/1"] {
            XCTAssertFalse(try blocked(url, p), url)
        }
    }

    func testOnlyArtifactsMayEval() {
        XCTAssertTrue(SealedPolicy(kind: .artifact).contentSecurityPolicy.contains("'unsafe-eval'"))
    }

    func testDeclaredHosts() throws {
        let p = SealedPolicy(kind: .mcpApp, connect: ["https://api.example.org", "wss://live.example.org:8443"],
                             resources: ["https://*.cdn.example.net"])
        XCTAssertTrue(p.contentSecurityPolicy.contains("connect-src https://api.example.org wss://live.example.org:8443"))
        XCTAssertEqual(p.declaredHosts, ["api.example.org", "live.example.org", "cdn.example.net"])
        XCTAssertFalse(try blocked("https://api.example.org/x", p))
        XCTAssertFalse(try blocked("https://api.example.org:444/x", p))
        XCTAssertFalse(try blocked("wss://live.example.org:8443/x", p))
        XCTAssertFalse(try blocked("https://a.cdn.example.net/x.js", p))
        for url in ["http://api.example.org/x", "https://api.example.org.evil.com/x", "https://api.example.org@evil.com/",
                    "https://api.example.org:1@evil.com/", "https://evil.com/https://api.example.org/",
                    "https://cdn.example.net/x", "https://evil.com/.cdn.example.net/", "https://a.cdn.example.net@evil.com/",
                    "wss://live.example.org/x", "https://apixexample.org/"] {
            XCTAssertTrue(try blocked(url, p), url)
        }
    }

    func testRefusedDeclarations() {
        let bad = ["*", "https://*", "https://*.com", "http://a.example", "https://a.example/path", "data:", "'unsafe-eval'",
                   "https://a.example; script-src *", "https://a.example https://b.example", "https://-a.example",
                   "https://a.example:999999", "https://localhost", "cerea-sealed:"]
        let p = SealedPolicy(kind: .mcpApp, connect: bad)
        XCTAssertEqual(p.connectDomains, [])
        XCTAssertEqual(p.dropped.count, bad.count)
    }

    func testCereasOwnOriginIsNeverGranted() {
        let own = ["https://chat.example.org"]
        let p = SealedPolicy(kind: .mcpApp, connect: ["https://chat.example.org", "https://*.example.org", "https://other.net"],
                             resources: ["https://chat.example.org:443"], ownOrigins: own)
        XCTAssertEqual(p.connectDomains, ["https://other.net"])
        XCTAssertEqual(p.resourceDomains, [])
    }

    func testHeaders() {
        let h = SealedPolicy(kind: .artifact).responseHeaders(mimeType: "text/html", length: 3)
        XCTAssertEqual(h["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(h["Content-Security-Policy"], SealedPolicy(kind: .artifact).contentSecurityPolicy)
        XCTAssertEqual(h["X-Content-Type-Options"], "nosniff")
    }

    /// A page's own `function open()` would not run after a property that cannot be redefined.
    func testTheGuardLeavesThePagesOwnOpenAlone() {
        XCTAssertTrue(SealedPolicy.guardScript.contains("w.open=function(){return null;}"))
        XCTAssertFalse(SealedPolicy.guardScript.contains("define(w,'open'"))
    }

    func testHostAllowList() {
        XCTAssertEqual(SealedPolicy(kind: .artifact).networkHostAllowList, [])
        XCTAssertEqual(SealedPolicy(kind: .mcpApp, connect: ["wss://live.example.org:8443"]).networkHostAllowList, ["live.example.org"])
        // The list is of exact hosts, so a wildcard cannot be on it.
        XCTAssertNil(SealedPolicy(kind: .mcpApp, resources: ["https://*.cdn.example.net"]).networkHostAllowList)
    }

    func testOnlyAFramesOwnDocumentMayLoadBesidesThePage() {
        XCTAssertTrue(SealedPolicy.isFrameDocument(URL(string: "about:srcdoc"), isMainFrame: false))
        XCTAssertFalse(SealedPolicy.isFrameDocument(URL(string: "about:srcdoc"), isMainFrame: true))
        XCTAssertFalse(SealedPolicy.isFrameDocument(URL(string: "about:srcdoc"), isMainFrame: nil))
        for url in ["about:blank", "about:srcdoc?x", "about:srcdoc#x", "data:text/html,x", "https://a.example/", "cerea-sealed://page/index.html"] {
            XCTAssertFalse(SealedPolicy.isFrameDocument(URL(string: url), isMainFrame: false), url)
        }
        XCTAssertFalse(SealedPolicy.isFrameDocument(nil, isMainFrame: false))
    }

    /// Its behaviour needs a WebKit; this holds the parts that the reasoning rests on.
    func testLinkGuardScript() {
        let script = SealedPolicy.linkGuardScript
        for part in ["'click',onClick,true", "'auxclick',onClick,true", "'dispatchEvent'", "HTMLElement.prototype,'click',press", "'attachShadow'",
                     "options.mode='open'", "'open'", "'writeln'", "configurable:false"] {
            XCTAssertTrue(script.contains(part), part)
        }
    }

    func testAScriptStringCannotEndTheScript() {
        let text = SealedDocuments.scriptString("const x = '</script><script>alert(1)</script><!--'")
        XCTAssertFalse(text.contains("</"))
        XCTAssertFalse(text.contains("<!--"))
    }

    func testBridge() throws {
        let bridge = MCPAppBridge(allowedTools: ["add"])
        guard case .reply(let hello) = bridge.handle(#"{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{}}"#) else {
            return XCTFail("no answer to initialize")
        }
        XCTAssertTrue(hello.contains("\"protocolVersion\":\"2026-01-26\""))
        XCTAssertEqual(bridge.handle(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"add","arguments":{"b":3,"a":2}}}"#),
                       .callTool(id: .string("a"), name: "add", argumentsJSON: #"{"a":2,"b":3}"#))
        for refused in [#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"other"}}"#,
                        #"{"jsonrpc":"2.0","id":3,"method":"ui/open-link","params":{"url":"https://evil.example"}}"#] {
            guard case .reply(let text) = bridge.handle(refused) else { return XCTFail(refused) }
            XCTAssertTrue(text.contains("\"error\""), text)
        }
        for ignored in ["", "[]", "{", #"{"id":1,"method":"ping"}"#, #"{"jsonrpc":"2.0","method":"tools/call"}"#,
                        #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,
                        #"{"jsonrpc":"2.0","id":false,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":1,"result":{}}"#,
                        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\",\"params\":\"" + String(repeating: "a", count: 70_000) + "\"}"] {
            XCTAssertEqual(bridge.handle(ignored), .ignore, String(ignored.prefix(60)))
        }
        XCTAssertTrue(MCPAppBridge.toolResult(.number(4), text: "sum: 5").contains("\"text\":\"sum: 5\""))
    }

    func testHostilePagesNameOnlyTheListener() {
        let t = HostileCase.Target(host: "10.0.0.2", tcpPort: 1111, udpPort: 2222)
        XCTAssertEqual(Set(HostileCase.all.map(\.id)).count, HostileCase.all.count)
        for c in HostileCase.all {
            let page = c.page(t)
            XCTAssertTrue(page.contains("10.0.0.2"), c.id)
            for part in page.components(separatedBy: "://").dropFirst() { XCTAssertTrue(part.hasPrefix("10.0.0.2:"), c.id) }
        }
    }

    /// For `scripts/test-link-guard.js`, which tries the pages in a browser engine.
    func testWriteTheLinkPagesForTheBrowserTest() throws {
        guard let directory = ProcessInfo.processInfo.environment["CEREA_LINK_PAGES"] else {
            throw XCTSkip("set CEREA_LINK_PAGES to write them")
        }
        let target = HostileCase.Target(host: "127.0.0.1", tcpPort: 11111, udpPort: 2222)
        for c in HostileCase.all where c.id.hasPrefix("link-click") {
            try c.page(target).write(toFile: directory + "/" + c.id + ".html", atomically: true, encoding: .utf8)
        }
    }
}

final class HostilePageTests: XCTestCase {
    func testEveryCaseSetsItsMarker() {
        let t = HostileCase.Target(host: "10.0.0.2", tcpPort: 1, udpPort: 2)
        for c in HostileCase.all {
            let page = c.page(t)
            XCTAssertEqual(page.components(separatedBy: "window.__ran=\"\(c.id)\"").count, 2, c.id)
            XCTAssertFalse(page.contains("/*mark*/"), c.id)
        }
        // A script case marks inside its own script.
        let fetch = HostileCase.all.first { $0.id == "fetch" }!.page(t)
        XCTAssertTrue(fetch.contains("catch(e){}window.__ran=\"fetch\"</script>"), fetch)
    }

    func testPrefetchIsSwitchedOffByHeader() {
        XCTAssertEqual(SealedPolicy(kind: .mcpApp).responseHeaders(mimeType: "text/html", length: 1)["X-DNS-Prefetch-Control"], "off")
    }
}
