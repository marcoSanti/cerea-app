import XCTest
@testable import CereaCore

private func object(_ json: String) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
}

final class ModelsTests: XCTestCase {
    func testDates() {
        XCTAssertEqual(parseDate("1970-01-01T00:00:01Z"), Date(timeIntervalSince1970: 1))
        XCTAssertEqual(parseDate("1970-01-01T00:00:01.500Z"), Date(timeIntervalSince1970: 1.5))
        XCTAssertNil(parseDate("yesterday"))
        XCTAssertNil(parseDate(3))
    }

    func testSummary() {
        let c = ConvSummary(object(#"{"_id":"a","title":"","updatedAt":"1970-01-01T00:00:01Z"}"#))
        XCTAssertEqual(c?.id, "a")
        XCTAssertEqual(c?.title, "New chat")
        XCTAssertNotNil(c?.updated)
        XCTAssertNil(ConvSummary(object("{}")))
    }

    func testConversationFollowsTheNewestChildAndSkipsSystem() {
        let c = ConversationData(object("""
        {"id":"c","rootMessageId":"r","modelId":"m","messages":[
          {"id":"r","from":"system","children":["u"]},
          {"id":"u","from":"user","content":"hi","children":["a1","a2"],"files":[{"name":"f","mime":"text/plain"}]},
          {"id":"a1","from":"assistant","content":"old"},
          {"id":"a2","from":"assistant","content":"new","children":["u"]}]}
        """))
        XCTAssertEqual(c?.model, "m")
        XCTAssertEqual(c?.path.map(\.id), ["u", "a2"])
        XCTAssertEqual(c?.path.first?.files, [FileRef(name: "f", mime: "text/plain")])
    }

    func testModel() {
        let m = ModelInfo(object(#"{"id":"m","displayName":"","name":"N","multimodal":true,"promptExamples":[{"prompt":"p"},{"prompt":""}]}"#))
        XCTAssertEqual(m?.name, "N")
        XCTAssertEqual(m?.examples, [PromptExample(title: "p", prompt: "p")])
        XCTAssertEqual(m?.multimodal, true)
        XCTAssertNil(ModelInfo(object(#"{"id":"m","unlisted":true}"#)))
    }

    func testAgentLists() {
        XCTAssertNil(AgentDevice(object(#"{"id":"d","status":"pending"}"#)))
        XCTAssertEqual(AgentDevice(object(#"{"id":"d","status":"paired","backends":[{"id":"x"}]}"#))?.backends, ["x"])
        let s = WebAgentSession(object(#"{"id":"s","workspaceId":"w","state":"waiting-permission","parentId":"p"}"#), device: "d")
        XCTAssertEqual(s?.state, .waitingPermission)
        XCTAssertEqual(s?.isChild, true)
        XCTAssertEqual(s?.title, "New session")
    }

    func testDayGroups() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = parseDate("2026-06-15T12:00:00Z")!
        func chat(_ id: String, _ daysAgo: Double?) -> ConvSummary {
            var c = ConvSummary(id: id, title: id)
            c.updated = daysAgo.map { now.addingTimeInterval(-$0 * 86400) }
            return c
        }
        let groups = DayGroup.groups([chat("a", 0), chat("b", 1), chat("c", 3), chat("d", 10), chat("e", nil)], now: now, calendar: cal)
        XCTAssertEqual(groups.map(\.title), ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Earlier"])
    }

    func testImagesAreReducedToAtMost2048Pixels() {
        XCTAssertNil(AttachmentRules.reducedSize(width: 2048, height: 100))
        let wide = AttachmentRules.reducedSize(width: 4032, height: 3024)
        XCTAssertEqual(wide?.width, 2048)
        XCTAssertEqual(wide?.height, 1536)
        let tall = AttachmentRules.reducedSize(width: 1, height: 10000)
        XCTAssertEqual(tall?.width, 1)
        XCTAssertEqual(tall?.height, 2048)
    }

    func testAttachmentRules() {
        func why(_ mime: String, size: Int = 1, multimodal: Bool = false) -> String? {
            AttachmentRules.refusal(name: "f", mime: mime, size: size, multimodal: multimodal, current: [])
        }
        XCTAssertNil(why("text/csv"))
        XCTAssertNil(why("application/pdf"))
        XCTAssertNil(why("image/png", multimodal: true))
        XCTAssertNotNil(why("image/png"))
        XCTAssertNotNil(why("video/mp4"))
        XCTAssertNotNil(why("text/plain", size: AttachmentRules.maxFile + 1))
    }
}

final class TextTests: XCTestCase {
    func testReplyParts() {
        let p = ReplyParts.split("a<think>b</think>c<think>d")
        XCTAssertEqual(p.map(\.text), ["a", "b", "c", "d"])
        XCTAssertEqual(p.map(\.kind), [.answer, .think(open: false), .answer, .think(open: true)])
        XCTAssertEqual(ReplyParts.split("<think>").map(\.kind), [.think(open: true)])
        XCTAssertEqual(ReplyParts.split("  "), [])
    }

    func testMarkdownKinds() {
        XCTAssertEqual(MarkdownBlock.parse("# T\n\ntext\nmore\n\n$$\na=1\n$$\n```py\n$$\n```\n> q\n---"),
                       [.heading(1, "T"), .paragraph("text\nmore"), .math("a=1"), .code(language: "py", text: "$$"), .quote("q"), .rule])
        XCTAssertEqual(MarkdownBlock.parse("$$\nx"), [.math("x")])
        XCTAssertEqual(MarkdownBlock.parse("```\nx"), [.code(language: "", text: "x")])
    }

    func testMarkdownBlocks() {
        let text = "# T\nfirst\nsecond\n\n- a\n  2. b\n> q\n---\n|h|i|\n|--|--|\n|1|2|\n```swift\n  x\n```"
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .heading(1, "T"), .paragraph("first\nsecond"),
            .bullet(marker: "•", text: "a", depth: 0), .bullet(marker: "2.", text: "b", depth: 1),
            .quote("q"), .rule, .table([["h", "i"], ["1", "2"]]), .code(language: "swift", text: "  x"),
        ])
    }

    func testAnUnfinishedCodeBlockIsShown() {
        XCTAssertEqual(MarkdownBlock.parse("```\na"), [.code(language: "", text: "a")])
    }
}

final class AgentFoldTests: XCTestCase {
    private func fold(_ updates: String...) -> AgentFold {
        var f = AgentFold()
        for u in updates { f.apply(object(u)) }
        return f
    }

    func testStreamedTextJoinsAndAResumedPartGetsItsOwnId() {
        let f = fold(#"{"type":"stream","partId":"1","token":"a"}"#, #"{"type":"stream","partId":"1","token":"b"}"#,
                     #"{"type":"reasoning","token":"r"}"#,
                     #"{"type":"stream","partId":"1","token":"c"}"#, #"{"type":"stream","partId":"1","token":"d"}"#)
        XCTAssertEqual(f.items.map(\.kind), [.text("ab"), .reasoning("r"), .text("cd")])
        XCTAssertEqual(Set(f.items.map(\.id)).count, 3)
    }

    func testTheEchoConfirmsAPendingMessageAndReplaysAreSkipped() {
        var f = AgentFold()
        f.addPending("hi", id: "local1")
        XCTAssertTrue(f.running)
        for u in [#"{"type":"messageBoundary","role":"user","messageId":"m"}"#, #"{"type":"user","text":"hi"}"#,
                  #"{"type":"messageBoundary","role":"user","messageId":"m"}"#, #"{"type":"user","text":"hi"}"#] {
            f.apply(object(u))
        }
        XCTAssertEqual(f.items.map(\.kind), [.user("hi", pending: false)])
    }

    func testToolCallThenResult() {
        let f = fold(#"{"type":"tool","subtype":"call","uuid":"t","call":{"name":"bash","parameters":{"command":"ls /a\n-l"}}}"#,
                     #"{"type":"tool","subtype":"result","uuid":"t","result":{"status":"success","outputs":[{"text":"out"}]}}"#)
        guard case .tool(let name, let summary, let state, let input, let output)? = f.items.first?.kind else { return XCTFail() }
        XCTAssertEqual(f.items.count, 1)
        XCTAssertEqual(name, "bash")
        XCTAssertEqual(summary, "ls /a -l")
        XCTAssertEqual(state, .done)
        XCTAssertTrue(input.contains("ls /a"))
        XCTAssertEqual(output, "out")
    }

    func testApprovalIsAnsweredAndTurnStateReportsActivity() {
        var f = fold(#"{"type":"elicitation","request":{"elicitationId":"e","toolApproval":{"tool":"bash"}}}"#,
                     #"{"type":"elicitation","subtype":"resolved","elicitationId":"e","action":"accept"}"#)
        guard case .approval(_, _, _, _, _, _, let answer)? = f.items.first?.kind else { return XCTFail() }
        XCTAssertEqual(answer, "Allowed")
        XCTAssertTrue(f.apply(object(#"{"type":"turnState","state":"error","error":"boom"}"#)))
        XCTAssertFalse(f.running)
        XCTAssertEqual(f.items.last?.kind, .notice("boom"))
        f.apply(object(#"{"type":"reset"}"#))
        XCTAssertTrue(f.items.isEmpty)
    }
}
