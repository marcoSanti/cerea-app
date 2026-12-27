import XCTest
@testable import CereaCore

final class DayBucketTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }
    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testBuckets() {
        let now = date("2026-03-15T09:00:00Z")
        func of(_ s: String) -> DayBucket { .of(date(s), now: now, calendar: calendar) }
        XCTAssertEqual(of("2026-03-15T00:30:00Z"), .today)
        XCTAssertEqual(of("2026-03-14T22:30:00Z"), .yesterday)   // 23:30 in Rome
        XCTAssertEqual(of("2026-03-14T23:30:00Z"), .today)       // past midnight there
        XCTAssertEqual(of("2026-03-10T12:00:00Z"), .previousWeek)
        XCTAssertEqual(of("2026-02-20T12:00:00Z"), .previousMonth)
        XCTAssertEqual(of("2026-01-02T12:00:00Z"), .month(year: 2026, month: 1))
        XCTAssertEqual(of("2026-03-16T12:00:00Z"), .today)
        XCTAssertEqual(DayBucket.of(nil), .earlier)
    }

    func testGroups() {
        let now = date("2026-03-15T09:00:00Z")
        let items = ["2026-03-10T12:00:00Z", "2026-03-15T08:00:00Z", "2026-03-09T12:00:00Z"].map(date)
        let groups = DayBucket.group(items, date: { $0 }, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.bucket), [.today, .previousWeek])
        XCTAssertEqual(groups[1].items, [items[0], items[2]])
    }
}

final class StickToBottomTests: XCTestCase {
    func testFollowsGrowingText() {
        var s = StickToBottom()
        XCTAssertNil(s.observe(offset: 500, content: 1000, viewport: 500))
        XCTAssertEqual(s.observe(offset: 500, content: 1200, viewport: 500), 700)
        XCTAssertTrue(s.following)
        XCTAssertFalse(s.showsJump)
    }

    /// A window that changes its size just before the view goes to a message far up: looked at while
    /// still at the end, it must not follow again, or it is pulled back from the message.
    func testOnTheWayToAMessageNothingIsFollowed() {
        var s = StickToBottom()
        XCTAssertNil(s.observe(offset: 500, content: 1000, viewport: 500))
        s.hold()
        XCTAssertNil(s.observe(offset: 500, content: 1000, viewport: 500, going: true))
        XCTAssertFalse(s.following)
        // The scroll to the message, then more height.
        XCTAssertNil(s.observe(offset: 0, content: 1000, viewport: 500, going: true))
        XCTAssertNil(s.observe(offset: 0, content: 1200, viewport: 500))
        XCTAssertFalse(s.following)
        XCTAssertTrue(s.showsJump)
        // The message was the last one: it follows again once there.
        XCTAssertNil(s.observe(offset: 700, content: 1200, viewport: 500, going: true))
        XCTAssertFalse(s.following)
        // A line was written meanwhile.
        s.arrived(offset: 700, content: 1220, viewport: 500, written: true)
        XCTAssertTrue(s.following)
        XCTAssertEqual(s.observe(offset: 700, content: 1220, viewport: 500), 720)
        // A long last message, gone to at its top, is not the end.
        s.arrived(offset: 300, content: 1220, viewport: 500, written: true)
        XCTAssertFalse(s.following)
        // One whose top is just above the end, with nothing being written, is not moved past it.
        s.arrived(offset: 700, content: 1220, viewport: 500, written: false)
        XCTAssertFalse(s.following)
        XCTAssertNil(s.observe(offset: 700, content: 1220, viewport: 500))
        s.arrived(offset: 720, content: 1220, viewport: 500, written: false)
        XCTAssertTrue(s.following)
    }

    func testScrollingUpStopsFollowing() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        XCTAssertNil(s.observe(offset: 200, content: 1000, viewport: 500, byUser: true))
        XCTAssertFalse(s.following)
        XCTAssertTrue(s.showsJump)
        XCTAssertNil(s.observe(offset: 200, content: 2000, viewport: 500))
        // Back at the bottom, it follows again.
        XCTAssertNil(s.observe(offset: 1490, content: 2000, viewport: 500, byUser: true))
        XCTAssertTrue(s.following)
    }

    func testASmallScrollUpIsNotPulledBackAndHidesTheButton() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        // One arrow key or wheel step, inside the slack.
        XCTAssertNil(s.observe(offset: 490, content: 1000, viewport: 500, byUser: true))
        XCTAssertNil(s.observe(offset: 490, content: 1100, viewport: 500))
        XCTAssertFalse(s.following)
        XCTAssertFalse(s.showsJump)
    }

    func testLargeTextAndAShrinkingWindowStaysAtTheEnd() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        // Narrower and shorter: longer content, and the layout moved the view up.
        XCTAssertEqual(s.observe(offset: 450, content: 1600, viewport: 350), 1250)
        XCTAssertEqual(s.observe(offset: 300, content: 1600, viewport: 350), 1250)
        XCTAssertTrue(s.following)
    }

    func testAViewLeftPastTheEndGoesBackToIt() {
        var s = StickToBottom()
        _ = s.observe(offset: 1500, content: 2000, viewport: 500)
        // The rows measured again and came out shorter: the view is over nothing.
        XCTAssertEqual(s.observe(offset: 1500, content: 1200, viewport: 400), 800)
        XCTAssertTrue(s.following)
        // Not while a user holds it there (the bounce at the end of a trackpad scroll).
        XCTAssertNil(s.observe(offset: 850, content: 1200, viewport: 400, byUser: true))
    }

    func testOpeningAFoldLeavesTheViewWhereItIs() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        XCTAssertNil(s.observe(offset: 500, content: 1300, viewport: 500, grows: false))
        XCTAssertFalse(s.following)
        XCTAssertTrue(s.showsJump)
        // Scrolled back to the end, it follows again.
        XCTAssertNil(s.observe(offset: 800, content: 1300, viewport: 500, byUser: true))
        XCTAssertTrue(s.following)
    }

    func testATallAskShowsItsTopFirst() {
        var s = StickToBottom()
        _ = s.observe(offset: 1500, content: 2000, viewport: 500)
        XCTAssertNil(s.reveal(top: 1700, height: 300, content: 2000, viewport: 500))
        XCTAssertTrue(s.following)
        XCTAssertEqual(s.reveal(top: 1200, height: 800, content: 2000, viewport: 500), 1192)
        XCTAssertFalse(s.following)
    }

    func testShrinkingContentIsNotAScroll() {
        var s = StickToBottom()
        _ = s.observe(offset: 1500, content: 2000, viewport: 500)
        XCTAssertNil(s.observe(offset: 700, content: 1200, viewport: 500))
        XCTAssertTrue(s.following)
        // A taller window moves the end up too.
        XCTAssertNil(s.observe(offset: 400, content: 1200, viewport: 800))
        XCTAssertTrue(s.following)
    }

    func testAScrollThatStopsShortIsNotTheUserGoingUp() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        XCTAssertEqual(s.observe(offset: 500, content: 1400, viewport: 500), 900)
        s.moved(to: 640)
        XCTAssertEqual(s.observe(offset: 640, content: 1400, viewport: 500), 900)
        XCTAssertTrue(s.following)
    }

    func testAResizeIsNotAScroll() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        // Larger text: taller content, and the system kept a smaller offset.
        XCTAssertEqual(s.observe(offset: 400, content: 1500, viewport: 450), 1050)
        XCTAssertTrue(s.following)
    }

    func testTheUsersScrollWinsOverNewText() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        XCTAssertNil(s.observe(offset: 460, content: 1100, viewport: 500, byUser: true))
        XCTAssertFalse(s.following)
        XCTAssertNil(s.observe(offset: 460, content: 1200, viewport: 500))
    }

    func testNothingMovesUnderTheUsersHand() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        XCTAssertNil(s.observe(offset: 500, content: 1200, viewport: 500, byUser: true))
        XCTAssertEqual(s.observe(offset: 500, content: 1200, viewport: 500), 700)
    }

    func testJump() {
        var s = StickToBottom()
        _ = s.observe(offset: 500, content: 1000, viewport: 500)
        _ = s.observe(offset: 0, content: 1000, viewport: 500, byUser: true)
        XCTAssertEqual(s.jump(), 500)
        XCTAssertTrue(s.following)
        XCTAssertFalse(s.showsJump)
    }
}

final class DraftsTests: XCTestCase {
    func testDraftsPerChat() throws {
        var d = Drafts()
        d["a"] = "hello "
        d[nil] = "new"
        XCTAssertEqual(d["a"], "hello ")
        XCTAssertEqual(d[nil], "new")
        XCTAssertEqual(d["b"], "")
        // Blank text is what the field shows: it stays until it is deleted.
        d["a"] = " \n"
        XCTAssertEqual(d["a"], " \n")
        d["a"] = ""
        XCTAssertEqual(d.count, 1)
        let back = try JSONDecoder().decode(Drafts.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
    }

    func testWhatWasTakenBackGoesBeforeWhatIsTyped() {
        var d = Drafts()
        d["a"] = "typed"
        d.putBack("one", to: "a")
        d.putBack("two", to: "a", after: "one")
        XCTAssertEqual(d["a"], "one\n\ntwo\n\ntyped")
        // What came back before is no longer there: before all.
        d["a"] = "changed"
        d.putBack("three", to: "a", after: "one\n\ntwo")
        XCTAssertEqual(d["a"], "three\n\nchanged")
    }

    func testWhatOnlyThisDeviceHadIsBackAtTheNextLaunch() throws {
        var d = Drafts()
        d["new-1"] = "for a chat never made"
        d.kept = [UnsentText(chatID: "a", text: "not confirmed")]
        var back = try JSONDecoder().decode(Drafts.self, from: JSONEncoder().encode(d))
        back.recover()
        XCTAssertEqual(back["a"], "not confirmed")
        XCTAssertEqual(back[nil], "for a chat never made")
        XCTAssertEqual(back.count, 2)
        XCTAssertNil(back.kept)
    }
}

final class DraftOwnerTests: XCTestCase {
    func testAnotherAccountsDraftsAreDropped() throws {
        var d = Drafts()
        d["a"] = "typed before signing in was kept"
        XCTAssertFalse(d.claim("server\none"))
        var back = try JSONDecoder().decode(Drafts.self, from: JSONEncoder().encode(d))
        XCTAssertFalse(back.claim("server\none"))
        XCTAssertEqual(back.count, 1)
        XCTAssertTrue(back.claim("server\ntwo"))
        XCTAssertEqual(back.count, 0)
    }

    func testAStarterDoesNotReplaceTypedText() {
        var d = Drafts()
        d.offer("Help me plan ", for: nil)
        XCTAssertEqual(d[nil], "Help me plan ")
        d[nil] = "my own words"
        d.offer("Draft ", for: nil)
        XCTAssertEqual(d[nil], "my own words")
    }
}

final class PlainTextTests: XCTestCase {
    func testControlsAndInvisibleCharactersAreWrittenOut() {
        XCTAssertEqual(PlainText.visible("rm -rf \u{202E}fdp.exe"), "rm -rf ⟨U+202E⟩fdp.exe")
        XCTAssertEqual(PlainText.visible("a\u{200B}b\u{FEFF}c\u{AD}d"), "a⟨U+200B⟩b⟨U+FEFF⟩c⟨U+00AD⟩d")
        XCTAssertEqual(PlainText.visible("\u{2066}x\u{2069}\u{200F}\u{061C}"), "⟨U+2066⟩x⟨U+2069⟩⟨U+200F⟩⟨U+061C⟩")
        XCTAssertEqual(PlainText.visible("x\u{0}y\u{1B}[31m\u{2028}z\u{E0041}\u{3164}\u{2800}"),
                       "x⟨U+0000⟩y⟨U+001B⟩[31m⟨U+2028⟩z⟨U+E0041⟩⟨U+3164⟩⟨U+2800⟩")
        XCTAssertEqual(PlainText.visible("one\r\ntwo\rthree\tend"), "one\ntwo⟨U+000D⟩three\tend")
    }

    func testMarkdownAndOrdinaryTextStayAsWritten() {
        let text = "```sh\ncat a\\ b\n```\n[link](https://x.org/a) مرحبا é 日本　語 👨‍👩‍👧 ❤️ 👍🏽"
        XCTAssertEqual(PlainText.visible(text), text)
        // A joiner outside an emoji is shown.
        XCTAssertEqual(PlainText.visible("pay\u{200D}pal 1\u{200D}2"), "pay⟨U+200D⟩pal 1⟨U+200D⟩2")
    }
}

final class FoldedTextTests: XCTestCase {
    func testByLinesAndByCharacters() {
        XCTAssertNil(FoldedText.preview("a\nb", lines: 3, characters: 10))
        XCTAssertEqual(FoldedText.preview("a\nb\nc\nd", lines: 2, characters: 100), "a\nb")
        XCTAssertEqual(FoldedText.preview(String(repeating: "x", count: 50), lines: 3, characters: 10), "xxxxxxxxxx")
        XCTAssertNil(FoldedText.preview("abc", lines: 3, characters: 3))
    }

    func testCountdown() {
        XCTAssertEqual(Countdown.clock(245), "4:05")
        XCTAssertEqual(Countdown.clock(3723), "1:02:03")
        XCTAssertEqual(Countdown.clock(0.2), "0:01")
        XCTAssertEqual(Countdown.clock(-5), "0:00")
    }

    func testAttachables() {
        let file = URL(fileURLWithPath: "/a/b.txt"), folder = URL(fileURLWithPath: "/a/c")
        let link = URL(string: "https://x.org")!
        XCTAssertEqual(Attachables.sort([file, folder, link]) { $0 == folder },
                       Attachables.Sorted(files: [file], folders: [folder], links: [link]))
    }

    func testAnOpenCodeBlock() {
        XCTAssertTrue(MarkdownBlock.endsInCode("text\n```swift\nlet a"))
        XCTAssertFalse(MarkdownBlock.endsInCode("```\nx\n```\nafter"))
        XCTAssertFalse(MarkdownBlock.endsInCode("$$\n```\n$$"))
    }
}

final class AnswerOtherTests: XCTestCase {
    func testAnEmptySomethingElseIsNotSent() {
        XCTAssertFalse(AnswerRules.complete(required: ["a"], values: ["a": ["x", ""]], others: [" "]))
        XCTAssertTrue(AnswerRules.complete(required: ["a"], values: ["a": ["x", "mine"]], others: ["mine"]))
    }
}

final class TextDirectionTests: XCTestCase {
    func testDirection() {
        XCTAssertTrue(TextDirection.isRightToLeft("مرحبا world"))
        XCTAssertTrue(TextDirection.isRightToLeft("1. שלום"))
        XCTAssertFalse(TextDirection.isRightToLeft("hello مرحبا"))
        XCTAssertFalse(TextDirection.isRightToLeft("123 --"))
    }
}

final class SyntaxColorsTests: XCTestCase {
    private func text(_ code: String, _ language: String) -> [(String, SyntaxColors.Kind)] {
        let utf16 = Array(code.utf16)
        return SyntaxColors.spans(code, language: language).map {
            (String(decoding: utf16[$0.start..<$0.start + $0.length], as: UTF16.self), $0.kind)
        }
    }

    func testSwift() {
        let found = text("let a = \"é🎉 \\\" x\" // no \"string\"\nfoo(12.5)", "Swift")
        XCTAssertEqual(found.map(\.0), ["let", "\"é🎉 \\\" x\"", "// no \"string\"", "foo", "12.5"])
        XCTAssertEqual(found.map(\.1), [.keyword, .string, .comment, .name, .number])
    }

    func testHashInsideShell() {
        XCTAssertEqual(text("echo $# # args", "sh").map(\.0), ["echo", "# args"])
    }

    func testSQLAnyCase() {
        XCTAssertEqual(text("SELECT x -- y", "sql").map(\.1), [.keyword, .comment])
    }

    func testUnclosedAndUnknown() {
        XCTAssertEqual(text("/* open", "c").map(\.0), ["/* open"])
        XCTAssertEqual(text("\"open\nnext", "c").map(\.0), ["\"open"])
        XCTAssertEqual(text("\"\"\"a\nb\"\"\"", "python").map(\.0), ["\"\"\"a\nb\"\"\""])
        XCTAssertTrue(SyntaxColors.spans("let a", language: "text").isEmpty)
        XCTAssertTrue(SyntaxColors.spans(String(repeating: "a", count: SyntaxColors.limit + 1), language: "c").isEmpty)
        XCTAssertEqual(text("ends with \\\" \\", "c").count, 1)
    }
}

final class AnswerRulesTests: XCTestCase {
    func testComplete() {
        XCTAssertTrue(AnswerRules.complete(required: [], values: [:]))
        XCTAssertFalse(AnswerRules.complete(required: ["a"], values: ["a": [" "]]))
        XCTAssertTrue(AnswerRules.complete(required: ["a"], values: ["a": ["x"]]))
    }

    func testArrowsInARadioGroup() {
        let options = ["a", "b", "c"]
        XCTAssertEqual(AnswerRules.neighbour(of: "a", in: options, forward: true), "b")
        XCTAssertEqual(AnswerRules.neighbour(of: "c", in: options, forward: false), "b")
        XCTAssertNil(AnswerRules.neighbour(of: "a", in: options, forward: false))
        XCTAssertNil(AnswerRules.neighbour(of: "c", in: options, forward: true))
        XCTAssertNil(AnswerRules.neighbour(of: "x", in: options, forward: true))
    }
}

final class MarkdownGroupTests: XCTestCase {
    func testGroups() {
        let groups = MarkdownGroup.group(MarkdownBlock.parse("- a\n  - b\n\n> one\n> two\n\ntext\n1. c"))
        XCTAssertEqual(groups, [
            .list([.init(marker: "•", text: "a", depth: 0), .init(marker: "•", text: "b", depth: 1)]),
            .quote("one\ntwo"),
            .block(.paragraph("text")),
            .list([.init(marker: "1.", text: "c", depth: 0)]),
        ])
    }
}

#if os(macOS) || os(Linux)
final class AskingRowTests: XCTestCase {
    func testAQuestionsCardStandsForItsToolRow() throws {
        let message = try JSONDecoder().decode(Message.self, from: Data("""
        {"id":"r","role":"assistant","status":"awaiting_input","parts":[],"files":[],"children":[],"updates":[
          {"type":"tool","subtype":"call","id":"u1","afterPart":0,"tool":{"uuid":"t1","call":{"name":"ask_user_question","parameters":{}}}},
          {"type":"tool","subtype":"call","id":"u2","afterPart":0,"tool":{"uuid":"t2","call":{"name":"search","parameters":{}}}}]}
        """.utf8))
        let ask = try JSONDecoder().decode(Approval.self, from: Data("""
        {"id":"q","conversationId":"c","messageId":"r","kind":"question","title":"Which?","notes":[],"facts":[],"risks":[],
         "fields":[{"name":"a","kind":"string","required":true}],"actions":[{"label":"Answer","action":"accept"}]}
        """.utf8))
        func names(_ asks: [Approval]) -> [String] {
            var builder = TranscriptBuilder()
            builder.approvals = asks
            return builder.messages(tree: MessageTree([message]), path: [message])[0].blocks.compactMap {
                if case .tool(let tool) = $0 { return tool.name }
                return nil
            }
        }
        XCTAssertEqual(names([ask]), ["search"])
        // With no card, the call is all there is to show.
        XCTAssertEqual(names([]), ["ask_user_question", "search"])
    }

    /// The server takes an approval that ran out of time as declined and goes on, a little later.
    func testAnApprovalNobodyAnsweredIsShownAsOver() throws {
        func ask(expires: TimeInterval?, status: String = "awaiting_input", request: String = "", then: String = "") throws -> LiveAsk? {
            let time = expires.map { "\"expiresAt\":\(Int(Date(timeIntervalSinceNow: $0).timeIntervalSince1970 * 1000))," } ?? ""
            let message = try JSONDecoder().decode(Message.self, from: Data("""
            {"id":"r","role":"assistant","status":"\(status)","parts":[],"files":[],"children":[],"updates":[
              {"type":"elicitation","subtype":"request","id":"u1","afterPart":0,"elicitation":{\(time)
                "request":{"elicitationId":"q","message":"Run it?","toolApproval":{"tool":"bash"}\(request)}}}\(then)]}
            """.utf8))
            let live = TranscriptBuilder().messages(tree: MessageTree([message]), path: [message])[0]
            // The server says when the reply is over, not the clock here.
            XCTAssertEqual(live.streaming, status == "awaiting_input")
            return live.blocks.lazy.compactMap { if case .ask(let ask) = $0 { return ask }; return nil }.first
        }
        let over = try ask(expires: -60)
        XCTAssertEqual(over?.status, .expired)
        XCTAssertEqual(over?.title, "Run it?")
        // Still open: its card comes with the list of approvals.
        XCTAssertNil(try ask(expires: 600))
        // The reply was stopped first.
        XCTAssertEqual(try ask(expires: 600, status: "stopped")?.status, .expired)
        // The reviewer let it run: nobody was asked.
        XCTAssertNil(try ask(expires: nil, status: "done", request: #","reviewing":true"#))
        XCTAssertEqual(try ask(expires: -60, then: """
            ,{"type":"elicitation","subtype":"resolved","id":"u2","afterPart":0,
              "elicitation":{"elicitationId":"q","action":"accept"}}
            """)?.status, .answered(.allowed))
    }
}
#endif
