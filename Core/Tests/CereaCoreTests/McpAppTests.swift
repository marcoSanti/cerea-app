#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The bridge's reading, the documents, and what a reply shows; no server.
final class McpAppBridgeTests: XCTestCase {
    private func read(_ text: String) -> MCPAppBridge.Request {
        MCPAppBridge.read(try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
    }

    func testOnlyTheFewRequestsAreRead() {
        XCTAssertEqual(read(#"{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"protocolVersion":"2025-11-21"}}"#),
                       .initialize(id: .int(1), version: "2025-11-21"))
        XCTAssertEqual(read(#"{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"protocolVersion":"1999"}}"#),
                       .initialize(id: .int(1), version: "2026-01-26"))
        XCTAssertEqual(read(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"add","arguments":{"a":2}}}"#),
                       .callTool(id: .string("a"), name: "add", arguments: ["a": .int(2)]))
        XCTAssertEqual(read(#"{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":300.5}}"#),
                       .sizeChanged(height: 300.5))
        for method in ["resources/read", "ui/download-file", "ui/update-model-context", "sampling/createMessage"] {
            XCTAssertEqual(read(#"{"jsonrpc":"2.0","id":2,"method":"\#(method)"}"#),
                           .refused(id: .int(2), code: -32601, message: "Method not found"))
        }
        XCTAssertEqual(read(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"a","arguments":[1]}}"#),
                       .refused(id: .int(3), code: -32602, message: "Invalid arguments"))
        for ignored in ["[]", #"{"id":1,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,
                        #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":1,"result":{}}"#,
                        #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"a"}}"#] {
            XCTAssertEqual(read(ignored), .ignore, ignored)
        }
    }

    func testASuggestedMessageIsTheUsersTextOnly() {
        func text(_ params: String) -> String? {
            guard case .message(_, let text) = read(#"{"jsonrpc":"2.0","id":1,"method":"ui/message","params":\#(params)}"#) else {
                XCTFail(params)
                return nil
            }
            return text
        }
        XCTAssertEqual(text(#"{"role":"user","content":[{"type":"text","text":" a "},{"type":"text","text":"b"}]}"#), "a \nb")
        XCTAssertEqual(text(#"{"role":"user","content":{"type":"text","text":"one"}}"#), "one")
        XCTAssertNil(text(#"{"role":"assistant","content":[{"type":"text","text":"a"}]}"#))
        XCTAssertNil(text(#"{"role":"user","content":[{"type":"text","text":"a"},{"type":"image","data":"x"}]}"#))
        XCTAssertNil(text(#"{"role":"user","content":[]}"#))
        XCTAssertNil(text(#"{"role":"user","content":[{"type":"text","text":"  "}]}"#))
        XCTAssertEqual(text(#"{"role":"user","content":[{"type":"text","text":"\#(String(repeating: "x", count: 5000))"}]}"#)?.count, 4000)
    }

    func testThePageStandsInItsOwnFrameUnderThePolicy() {
        let html = #"<p title="a&b">x</p><script>parent.postMessage(1,'*')</script>"#
        let wrapper = McpAppDocument.wrapper(html, contentSecurityPolicy: "default-src 'none'")
        XCTAssertTrue(wrapper.contains(#"<iframe id="view" sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc=""#))
        XCTAssertFalse(wrapper.contains("allow-same-origin"))
        // The page is all inside the attribute: nothing of it is markup of the wrapper.
        XCTAssertFalse(wrapper.contains("<p "))
        XCTAssertFalse(wrapper.contains("<script>"))
        let page = McpAppDocument.page(html, contentSecurityPolicy: #"a "b" <c>"#)
        XCTAssertTrue(page.hasPrefix(#"<!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="a &quot;b&quot; &lt;c>"><script>"#))
        XCTAssertTrue(page.hasSuffix(html))
        XCTAssertLessThan(page.range(of: "Content-Security-Policy")!.lowerBound, page.range(of: "cereaDiag")!.lowerBound)
    }

    func testOnlyThePagesFrameIsRelayed() {
        let script = McpAppDocument.relayScript
        for part in ["e.source!==f.contentWindow", "messageHandlers.mcpRoom", "if(window!==window.top) return;", "e.isTrusted", "loads>1"] {
            XCTAssertTrue(script.contains(part), part)
        }
        XCTAssertFalse(McpAppDocument.send("{\"a\":\"</script>\"}").contains("</"))
    }

    func testThePolicyNeverHoldsCereasOwnOrigin() {
        let app = McpApp.example(network: .init(connect: ["https://chat.example.org", "https://api.other.net"],
                                                resources: ["https://cdn.other.net"]))
        let policy = McpAppDocument.policy(app, ownOrigins: ["https://chat.example.org/chat"])
        XCTAssertEqual(policy.connectDomains, ["https://api.other.net"])
        XCTAssertEqual(policy.networkHostAllowList, ["api.other.net", "cdn.other.net"])
    }

    func testAReplyShowsThePageOfACallThatSucceeded() throws {
        let update = { (status: String, app: String) -> ToolUpdate in
            let json = """
            {"uuid":"c1","result":{"status":"\(status)","call":{"name":"show","parameters":{"data":"[1,2]","n":"3"}},
              "outputs":[{"text":"done","structured":{"k":1}}]\(app)}}
            """
            return try! JSONDecoder().decode(ToolUpdate.self, from: Data(json.utf8))
        }
        let app = #","app":{"id":"abc","connector":"base:x","server":"X","tool":"show","uri":"ui://x/p","network":{"connect":[]}}"#
        let live = try XCTUnwrap(LiveApp(conversationID: "c", messageID: "m", update: update("success", app), parameters: nil))
        XCTAssertEqual(live.input, ["data": .array([.int(1), .int(2)]), "n": .string("3")])
        XCTAssertEqual(live.result["content"], .array([.object(["type": .string("text"), "text": .string("done")])]))
        XCTAssertEqual(live.result["structuredContent"], .object(["k": .int(1)]))
        XCTAssertNil(LiveApp(conversationID: "c", messageID: "m", update: update("error", app), parameters: nil))
        XCTAssertNil(LiveApp(conversationID: "c", messageID: "m", update: update("success", ""), parameters: nil))
        // A page the app cannot read leaves the call's row.
        XCTAssertNil(update("success", #","app":{"id":1}"#).result?.app)

        let message = try JSONDecoder().decode(Message.self, from: Data("""
        {"id":"m","role":"assistant","parts":[],"status":"done","updates":[{"type":"tool","id":"u","afterPart":0,"tool":
        {"uuid":"c1","result":{"status":"success","outputs":[]\(app)}}}]}
        """.utf8))
        var builder = TranscriptBuilder()
        builder.conversationID = "c"
        XCTAssertEqual(builder.messages(tree: MessageTree(), path: [message]).first?.blocks.count, 1, "not where pages are not shown")
        builder.apps = true
        let blocks = builder.messages(tree: MessageTree(), path: [message]).first?.blocks ?? []
        guard blocks.count == 2, case .tool = blocks[0], case .app(let shown) = blocks[1] else { return XCTFail("\(blocks)") }
        XCTAssertEqual(shown.id, "c/m/c1")
    }

    func testOneSuggestionInTenSeconds() {
        var gate = McpAppSuggestionGate()
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(gate.allow(at: start))
        XCTAssertFalse(gate.allow(at: start + 9.9))
        XCTAssertTrue(gate.allow(at: start + 10))
    }
}

extension McpApp {
    static func example(network: Network = Network()) -> McpApp {
        var app = try! JSONDecoder().decode(McpApp.self, from: Data(
            #"{"id":"abc","connector":"base:x","server":"Weather","tool":"show","uri":"ui://x/p","size":10,"contentSecurityPolicy":"default-src 'none'"}"#.utf8))
        app.network = network
        return app
    }
}

/// What a page asks of the host, against a server.
@MainActor
final class McpAppSessionTests: APITestCase {
    private var time: TestPacing!
    private var sent: [[String: JSONValue]] = []

    private func session(app: McpApp = .example(), truncated: Bool = false, hold: Bool = false) async -> McpAppSession {
        time = TestPacing(holds: { hold ? $0 == 0.5 : $0 > 40 })
        let live = LiveApp(conversationID: "c", messageID: "m", callID: "call", app: app, input: ["q": .string("x")],
                           content: [.object(["type": .string("text"), "text": .string("ok")])], truncated: truncated)
        let session = McpAppSession(app: live, client: client, pacing: time.pacing,
                                    locale: Locale(identifier: "it_IT@calendar=gregorian"), timeZone: TimeZone(identifier: "Europe/Rome")!)
        await session.load()
        session.post = { [unowned self] text in
            sent.append((try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object ?? [:])
        }
        return session
    }

    private func page(_ session: McpAppSession, _ json: String) async {
        await session.receive(#"{"page":\#(json)}"#, mainFrame: true)
    }

    private func start(_ session: McpAppSession) async {
        await page(session, #"{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"protocolVersion":"2026-01-26"}}"#)
        await page(session, #"{"jsonrpc":"2.0","method":"ui/notifications/initialized"}"#)
    }

    private func callTool(_ id: Int, _ name: String = "add") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":{"a":1}}}"#
    }

    private func result(_ id: Int) -> JSONValue? { sent.last { $0["id"] == .int(id) }?["result"] }
    private func text(_ id: Int) -> String? { result(id)?["content"]?.array?.first?["text"]?.string }

    /// The server's answers to the calls, in turn; other routes serve the page.
    private func serve(_ calls: [(Int, String)], bodies: Box<[String: JSONValue]> = Box()) {
        let n = Counter()
        routes { request in
            if request.route == "/conversations/c/mcp-apps/abc/content" { return .json("<p>page</p>") }
            guard request.route == "/conversations/c/mcp-apps/calls" else { return nil }
            if let body = (try? JSONDecoder().decode(JSONValue.self, from: Data(request.body.utf8)))?.object { bodies.add(body) }
            let (status, body) = calls[min(n.next(), calls.count) - 1]
            return .json(body, status: status)
        }
    }

    nonisolated private static let done = (200, #"{"status":"done","result":{"content":[{"type":"text","text":"3"}]}}"#)
    nonisolated private static let asks = (200, #"{"status":"approval_required","approval":{"id":"11111111-1111-1111-1111-111111111111","tool":"x:add","server":"X","toolName":"add"}}"#)

    private func wait(_ what: String = "", _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testThePageIsReadAndToldTheToolsData() async throws {
        serve([])
        let session = await session()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(try XCTUnwrap(session.document).contains("&lt;p>page&lt;/p>"))
        session.setSize(width: 500, height: 240)
        await start(session)
        let hello = try XCTUnwrap(result(1))
        XCTAssertEqual(hello["protocolVersion"], .string("2026-01-26"))
        XCTAssertEqual(hello["hostContext"]?["theme"], .string("light"))
        XCTAssertEqual(hello["hostContext"]?["locale"], .string("it-IT-u-ca-gregory"))
        XCTAssertEqual(hello["hostContext"]?["containerDimensions"], .object(["width": .int(500), "maxHeight": .int(720)]))
        XCTAssertEqual(sent.compactMap { $0["method"]?.string },
                       ["ui/notifications/tool-input", "ui/notifications/tool-result"])
        XCTAssertEqual(sent[1]["params"], .object(["arguments": .object(["q": .string("x")])]))
        sent = []
        session.setTheme(dark: true)
        XCTAssertEqual(sent.first?["params"], .object(["theme": .string("dark")]), "only what changed")
    }

    func testAPageThatIsGoneOrCannotBeSealedIsNotShown() async {
        routes { _ in .json(#"{"code":"forbidden"}"#, status: 403) }
        var session = await session()
        XCTAssertEqual(session.phase, .unavailable)
        session = await self.session(app: .example(network: .init(resources: ["https://*.cdn.example.net"])))
        XCTAssertEqual(session.phase, .unsealable)
        XCTAssertNil(session.document)
    }

    func testAPageWithInputOrACallIsInUse() async {
        serve([Self.asks, Self.done])
        let session = await session()
        await start(session)
        XCTAssertFalse(session.inUse)
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        XCTAssertTrue(session.inUse)
        session.reload()
        XCTAssertFalse(session.inUse, "what was done in it is gone")
        await start(session)
        let call = Task { await page(session, callTool(2)) }
        await wait("asked") { !session.asks.isEmpty }
        XCTAssertTrue(session.calling)
        XCTAssertTrue(session.inUse)
        session.answer(session.asks[0].id, .deny)
        await call.value
        XCTAssertFalse(session.calling)
        session.close()
        XCTAssertFalse(session.inUse)
    }

    func testASecondBeginningOrDocumentClosesThePage() async {
        serve([])
        let session = await session()
        await start(session)
        await page(session, #"{"jsonrpc":"2.0","id":9,"method":"ui/initialize","params":{}}"#)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertNil(session.post)
        XCTAssertEqual(session.diagnostics.map(\.kind), ["closed"])
        session.reload()
        XCTAssertEqual(session.phase, .ready)
        session.post = { _ in }
        await session.receive(#"{"host":"navigated"}"#, mainFrame: true)
        XCTAssertEqual(session.phase, .closed)
    }

    /// Nothing but the wrapper's relay, in the main frame, speaks for the page.
    func testAnotherFrameOnlySaysThatTheUserActed() async {
        serve([Self.done])
        let session = await session()
        await start(session)
        sent = []
        await session.receive(#"{"page":\#(callTool(2))}"#, mainFrame: false)
        await session.receive(callTool(2), mainFrame: true)
        await session.receive(#"{"host":"navigated"}"#, mainFrame: false)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(sent.isEmpty)
    }

    func testACallGoesToThePagesConnector() async {
        let bodies = Box<[String: JSONValue]>()
        serve([Self.done], bodies: bodies)
        let session = await session()
        await start(session)
        await page(session, callTool(2))
        XCTAssertEqual(text(2), "3")
        XCTAssertEqual(bodies.all.first, ["connector": .string("base:x"), "tool": .string("add"), "arguments": .object(["a": .int(1)])])
    }

    func testACallThatNeedsApprovalRunsOnlyWithTheUsersChoice() async {
        let bodies = Box<[String: JSONValue]>()
        serve([Self.asks, Self.done], bodies: bodies)
        let session = await session(hold: true)
        await start(session)
        async let call: Void = page(session, callTool(2))
        await wait { !session.asks.isEmpty }
        let ask = session.asks[0]
        XCTAssertEqual(ask.tool, "add")
        XCTAssertTrue(ask.arguments.contains("\"a\" : 1"), ask.arguments)
        // Not the moment it appears.
        session.answer(ask.id, .once)
        XCTAssertEqual(session.asks.count, 1)
        await time.waitForSleeper { $0 == 0.5 }
        time.advance(0.5)
        await wait { session.armed }
        session.answer(ask.id, .conversation)
        await call
        XCTAssertEqual(text(2), "3")
        XCTAssertEqual(bodies.all.count, 2)
        XCTAssertEqual(bodies.all[1]["approval"], .object(["id": .string("11111111-1111-1111-1111-111111111111"),
                                                           "choice": .string("conversation")]))
        XCTAssertEqual(bodies.all[1]["arguments"], bodies.all[0]["arguments"])
    }

    func testDenyingAndClosingBothAnswerTheServer() async {
        let bodies = Box<[String: JSONValue]>()
        serve([Self.asks, (200, #"{"status":"denied"}"#)], bodies: bodies)
        let session = await session(hold: true)
        await start(session)
        async let first: Void = page(session, callTool(2))
        await wait { !session.asks.isEmpty }
        // A refusal needs no waiting.
        session.answer(session.asks[0].id, .deny)
        await first
        XCTAssertEqual(text(2), "The user denied this call.")
        XCTAssertEqual(bodies.all.last?["approval"]?["choice"], .string("deny"))

        serve([Self.asks, (200, #"{"status":"denied"}"#)], bodies: bodies)
        async let second: Void = page(session, callTool(3))
        await wait { !session.asks.isEmpty }
        session.close()
        await second
        XCTAssertEqual(bodies.all.count, 4)
        XCTAssertEqual(bodies.all.last?["approval"]?["choice"], .string("deny"))
        XCTAssertNil(result(3), "nothing is posted to a page that is gone")
    }

    func testASecondCallWaitsForTheChatsOnePlace() async {
        let bodies = Box<[String: JSONValue]>()
        serve([(409, #"{"code":"limit_reached"}"#), Self.done], bodies: bodies)
        let session = await session()
        await start(session)
        await page(session, callTool(2))
        XCTAssertEqual(text(2), "3")
        XCTAssertEqual(bodies.all.count, 2)
        XCTAssertEqual(time.slept, [0.4])
    }

    func testAPageIsHeldToTwentyCallsInTenSeconds() async {
        let bodies = Box<[String: JSONValue]>()
        serve([Self.done], bodies: bodies)
        let session = await session()
        await start(session)
        for id in 2...22 { await page(session, callTool(id)) }
        XCTAssertEqual(bodies.all.count, 20)
        XCTAssertEqual(text(22), "This view is making calls too fast.")
        time.advance(11)
        await page(session, callTool(23))
        XCTAssertEqual(text(23), "3")
    }

    func testWhatTheServerAsksToWaitIsWaited() async {
        let bodies = Box<[String: JSONValue]>()
        let n = Counter()
        routes { request in
            if request.route.hasSuffix("/content") { return .json("x") }
            guard request.route.hasSuffix("/calls") else { return nil }
            bodies.add([:])
            return n.next() == 1 ? .json(#"{"code":"rate_limited"}"#, status: 429, headers: ["Retry-After: 30"])
                : .json(Self.done.1)
        }
        let session = await session()
        await start(session)
        await page(session, callTool(2))
        await page(session, callTool(3))
        XCTAssertEqual(bodies.all.count, 1)
        time.advance(31)
        await page(session, callTool(4))
        XCTAssertEqual(text(4), "3")
    }

    func testALinkIsAskedAboutAndOnlyAWebAddress() async {
        serve([])
        let session = await session()
        await start(session)
        for (id, url) in [(2, "javascript:alert(1)"), (3, "file:///etc/passwd"), (4, "https://a@b.example/")] {
            await page(session, #"{"jsonrpc":"2.0","id":\#(id),"method":"ui/open-link","params":{"url":"\#(url)"}}"#)
            XCTAssertEqual(result(id), .object(["isError": .bool(true)]), url)
        }
        XCTAssertNil(session.link)
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        await page(session, #"{"jsonrpc":"2.0","id":5,"method":"ui/open-link","params":{"url":"https://example.org/a"}}"#)
        XCTAssertEqual(session.link?.host, "example.org")
        XCTAssertNil(result(5), "not before the user's answer")
        session.linkAnswered(true)
        XCTAssertEqual(result(5), .object([:]))
        XCTAssertNil(session.link)
    }

    private func openLink(_ session: McpAppSession, _ id: Int) async -> Bool {
        await page(session, #"{"jsonrpc":"2.0","id":\#(id),"method":"ui/open-link","params":{"url":"https://example.org/\#(id)"}}"#)
        return result(id) == nil && session.link?.url.lastPathComponent == String(id)
    }

    func testALinkIsAskedAboutOnlyAfterTheUsersInputOneAtATime() async {
        serve([Self.asks, (200, #"{"status":"denied"}"#)])
        let session = await session(hold: true)
        await start(session)
        func click() async {
            time.advance(1)
            await session.receive(#"{"host":"input"}"#, mainFrame: false)
        }
        var asked = await openLink(session, 2)
        XCTAssertFalse(asked, "no input")
        await click()
        time.advance(3.5)
        asked = await openLink(session, 3)
        XCTAssertFalse(asked, "too long after")
        await click()
        asked = await openLink(session, 4)
        XCTAssertTrue(asked)
        await click()
        asked = await openLink(session, 5)
        XCTAssertFalse(asked, "one question at a time")
        XCTAssertEqual(session.link?.url.lastPathComponent, "4")
        session.linkAnswered(true)
        asked = await openLink(session, 6)
        XCTAssertTrue(asked, "one input since the last question")
        session.linkAnswered(false)
        await click()
        asked = await openLink(session, 7)
        XCTAssertFalse(asked, "right after Cancel")
        time.advance(11)
        await click()
        asked = await openLink(session, 8)
        XCTAssertTrue(asked)
        session.linkAnswered(true)
        asked = await openLink(session, 9)
        XCTAssertFalse(asked, "one click, one question")
        async let call: Void = page(session, callTool(20))
        await wait { !session.asks.isEmpty }
        await click()
        asked = await openLink(session, 10)
        XCTAssertFalse(asked, "while a call waits for the user")
        session.answer(session.asks[0].id, .deny)
        await call
    }

    func testAModeChangeArmsTheButtonsAgainAndAPageCannotMakeOne() async {
        serve([Self.asks, (200, #"{"status":"denied"}"#)])
        let session = await session(hold: true)
        var announced = 0
        session.asked = { announced += 1 }
        await start(session)
        async let call: Void = page(session, callTool(2))
        await wait { !session.asks.isEmpty }
        XCTAssertEqual(announced, 1)
        await time.waitForSleeper { $0 == 0.5 }
        time.advance(0.5)
        await wait { session.armed }
        // The page asks for full screen just after an input: nothing moves while the question is open.
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        await page(session, #"{"jsonrpc":"2.0","id":3,"method":"ui/request-display-mode","params":{"mode":"fullscreen"}}"#)
        XCTAssertEqual(result(3)?["mode"], .string("inline"))
        XCTAssertFalse(session.fullScreen)
        XCTAssertTrue(session.armed)
        session.setFullScreen(true, byUser: true)
        XCTAssertFalse(session.armed)
        session.answer(session.asks[0].id, .once)
        XCTAssertEqual(session.asks.count, 1)
        await time.waitForSleeper { $0 == 0.5 }
        time.advance(0.5)
        await wait { session.armed }
        await page(session, #"{"jsonrpc":"2.0","id":4,"method":"ui/request-display-mode","params":{"mode":"inline"}}"#)
        XCTAssertTrue(session.fullScreen)
        session.setFullScreen(false, byUser: true)
        XCTAssertFalse(session.armed)
        session.answer(session.asks[0].id, .deny)
        await call
    }

    func testArgumentsThatCannotBeShownWholeCanOnlyBeDenied() async {
        let bodies = Box<[String: JSONValue]>()
        serve([Self.asks, (200, #"{"status":"denied"}"#)], bodies: bodies)
        let session = await session(hold: true)
        await start(session)
        let long = String(repeating: "x", count: 30_000)
        async let call: Void = page(session, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ad\u202ed","arguments":{"a":"\#(long)"}}}"#)
        await wait { !session.asks.isEmpty }
        XCTAssertEqual(session.asks[0].tool, "ad\\u202Ed")
        XCTAssertFalse(session.asks[0].whole)
        XCTAssertEqual(session.asks[0].arguments.unicodeScalars.count, 20_000)
        await time.waitForSleeper { $0 == 0.5 }
        time.advance(0.5)
        await wait { session.armed }
        session.answer(session.asks[0].id, .once)
        session.answer(session.asks[0].id, .conversation)
        XCTAssertEqual(session.asks.count, 1)
        session.answer(session.asks[0].id, .deny)
        await call
        XCTAssertEqual(bodies.all.last?["approval"]?["choice"], .string("deny"))
    }

    /// Pings and refused requests count too.
    func testAPageThatSendsTooMuchIsClosed() async {
        for method in ["ping", "sampling/createMessage"] {
            serve([])
            let session = await session()
            var closed = 0
            session.ended = { closed += 1 }
            await start(session)
            for n in 0..<700 { await page(session, #"{"jsonrpc":"2.0","id":\#(n + 10),"method":"\#(method)"}"#) }
            XCTAssertEqual(session.phase, .closed, method)
            XCTAssertEqual(session.closedBy, .flooding)
            XCTAssertEqual(closed, 1)
        }
        let session = await session()
        await start(session)
        await session.receive(#"{"page":"\#(String(repeating: "x", count: MCPAppBridge.maxMessageBytes))"}"#, mainFrame: true)
        XCTAssertEqual(session.closedBy, .flooding)
        session.reload()
        XCTAssertNil(session.closedBy)
        await session.receive(#"{"host":"flood"}"#, mainFrame: true)
        XCTAssertEqual(session.closedBy, .flooding)
    }

    func testAPageThatStoppedCanBeReloadedAndWordsOfAnEarlierViewAreNotTaken() async {
        serve([])
        let session = await session()
        await start(session)
        session.stopped()
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(session.closedBy, .stopping)
        session.reload()
        XCTAssertEqual(session.phase, .ready)
        session.post = { _ in }
        await session.receive(#"{"host":"navigated"}"#, mainFrame: true, generation: 0)
        XCTAssertEqual(session.phase, .ready)
        await session.receive(#"{"host":"navigated"}"#, mainFrame: true, generation: 1)
        XCTAssertEqual(session.phase, .closed)
    }

    /// A long message is read off the main actor; what follows it waits its turn.
    func testMessagesAreHandledInTheOrderTheyCame() async {
        serve([])
        let session = await session()
        await start(session)
        let long = String(repeating: "[1],", count: 100_000)
        // Tasks on the main actor, which start in the order they are made.
        let first = Task { await page(session, #"{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":100,"x":[\#(long)1]}}"#) }
        let second = Task { await page(session, #"{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":200}}"#) }
        await first.value
        await second.value
        XCTAssertEqual(session.height, 200)
    }

    func testFullScreenOnlyJustAfterTheUsersInput() async {
        serve([])
        let session = await session()
        await start(session)
        func ask(_ id: Int) async -> String? {
            await page(session, #"{"jsonrpc":"2.0","id":\#(id),"method":"ui/request-display-mode","params":{"mode":"fullscreen"}}"#)
            return result(id)?["mode"]?.string
        }
        var mode = await ask(2)
        XCTAssertEqual(mode, "inline", "no input")
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        time.advance(3.5)
        mode = await ask(3)
        XCTAssertEqual(mode, "inline", "too long after")
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        mode = await ask(4)
        XCTAssertEqual(mode, "fullscreen")
        session.setFullScreen(false, byUser: true)
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        mode = await ask(5)
        XCTAssertEqual(mode, "inline", "right after the user left")
        time.advance(11)
        await session.receive(#"{"host":"input"}"#, mainFrame: false)
        mode = await ask(6)
        XCTAssertEqual(mode, "fullscreen")
    }

    func testAMessageIsOnlySuggested() async {
        serve([])
        let session = await session()
        var offered: [String] = []
        session.suggest = { text, server in
            offered.append(server + ": " + text)
            return offered.count == 1
        }
        await start(session)
        let message = #""method":"ui/message","params":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#
        await page(session, #"{"jsonrpc":"2.0","id":2,"# + message)
        await page(session, #"{"jsonrpc":"2.0","id":3,"# + message)
        XCTAssertEqual(offered, ["Weather: hi", "Weather: hi"])
        XCTAssertEqual(result(2), .object([:]))
        XCTAssertEqual(result(3), .object(["isError": .bool(true)]))
        XCTAssertTrue(session.suggested)
    }

    func testHeightAndProblemsAreBounded() async {
        let reports = Box<String>()
        routes { request in
            if request.route.hasSuffix("/content") { return .json("x") }
            if request.route.hasSuffix("/reports") { reports.add(request.body); return .init(status: 204) }
            return nil
        }
        let session = await session()
        await start(session)
        await page(session, #"{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":10}}"#)
        XCTAssertEqual(session.height, 60)
        await page(session, #"{"jsonrpc":"2.0","method":"ui/notifications/size-changed","params":{"height":9000}}"#)
        XCTAssertEqual(session.height, 720)
        XCTAssertFalse(session.measured)
        await session.receive(#"{"diag":{"kind":"error","message":"ResizeObserver loop limit exceeded"}}"#, mainFrame: true)
        XCTAssertFalse(session.hasProblem)
        for n in 0..<30 {
            await session.receive(#"{"diag":{"kind":"error","message":"secret \#(n)","source":"https://a.example/x.js","line":3}}"#, mainFrame: true)
        }
        XCTAssertEqual(session.diagnostics.count, 20)
        await wait { !reports.all.isEmpty }
        XCTAssertEqual(reports.all.count, 1)
        XCTAssertFalse(reports.all[0].contains("secret"))
    }

    func testCutDataIsReadWholeBeforeThePageGetsIt() async {
        routes { request in
            if request.route.hasSuffix("/content") { return .json("x") }
            guard request.route == "/conversations/c/messages/m/tool-updates" else { return nil }
            return .json(#"{"updates":[{"type":"tool","id":"u","afterPart":0,"tool":{"uuid":"call","result":{"status":"success","outputs":[{"text":"whole"}],"app":{"id":"abc","connector":"base:x","server":"Weather","tool":"show","uri":"ui://x/p","input":{"q":"all of it"}}}}}]}"#)
        }
        let session = await session(truncated: true)
        await start(session)
        XCTAssertEqual(sent.first { $0["method"] == .string("ui/notifications/tool-input") }?["params"],
                       .object(["arguments": .object(["q": .string("all of it")])]))
    }
}
#endif
