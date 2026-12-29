import Foundation
import XCTest
@testable import CereaCore

// The cases of the web's `src/lib/utils/artifacts.spec.ts` and `turnVersions.spec.ts`. The tags in a
// reply's text are read by the server, which gives parts, so the cases on reading tags stay there.
final class ArtifactsTests: XCTestCase {
    private var parts = 0

    private func create(_ id: String, _ text: String, type: String = "html", title: String? = nil, complete: Bool = true) -> MessagePart {
        parts += 1
        var part = MessagePart(id: "p\(parts)", type: .artifact, text: text, complete: complete)
        part.identifier = id; part.operation = Open(.create); part.artifactType = type; part.title = title
        return part
    }

    private func update(_ id: String, _ edits: [(String, String)], title: String? = nil, complete: Bool = true) -> MessagePart {
        parts += 1
        var part = MessagePart(id: "p\(parts)", type: .artifact, complete: complete)
        part.identifier = id; part.operation = Open(.update); part.title = title
        part.edits = edits.map { try! decodeJSON(TextEdit.self, from: JSONEncoder().encode(["old": $0.0, "new": $0.1])) }
        return part
    }

    private func message(_ id: String, _ parts: [MessagePart], role: MessageRole = .assistant, live: Bool = false,
                         oneVersion: Bool = false) -> Message {
        var message = Message(id: id, role: role, parts: parts, status: live ? .running : .done)
        if oneVersion { message.oneVersionPerTurn = true }
        return message
    }

    private func fold(_ messages: [Message]) -> (ArtifactFold, [String: ArtifactRef]) {
        var fold = ArtifactFold()
        var refs: [String: ArtifactRef] = [:]
        for message in messages {
            for (part, ref) in fold.apply(message) { refs[message.id + ":" + part] = ref }
        }
        return (fold, refs)
    }

    // MARK: Applying an update

    private func applied(_ base: String, _ edits: [(String, String)]) -> ArtifactEditResult {
        ArtifactText.apply(edits.map { (old: $0.0, new: $0.1) }, to: base)
    }

    func testReplacesTheFirstPlaceOfEachPair() {
        XCTAssertEqual(applied("aaa bbb aaa", [("aaa", "xxx")]), ArtifactEditResult(content: "xxx bbb aaa", applied: 1, failed: 0))
    }

    func testAPairThatDoesNotMatchIsSkipped() {
        XCTAssertEqual(applied("hello world", [("nope", "x"), ("world", "there")]),
                       ArtifactEditResult(content: "hello there", applied: 1, failed: 1))
        XCTAssertEqual(applied("hello world", [("goodbye", "x")]), ArtifactEditResult(content: "hello world", applied: 0, failed: 1))
        XCTAssertEqual(applied("a", [("", "x")]).failed, 1)
    }

    func testPairsApplyOneAfterTheOther() {
        XCTAssertEqual(applied("v1", [("v1", "v2"), ("v2", "v3")]).content, "v3")
    }

    func testQuotesAndDashesAsTypedOrPlain() {
        XCTAssertEqual(applied("const greeting = “Hello”; // tag", [("\"Hello\"", "\"Goodbye\"")]).content,
                       "const greeting = \"Goodbye\"; // tag")
        XCTAssertEqual(applied("x = \"v\"", [("x = “v”", "x = \"w\"")]).content, "x = \"w\"")
        XCTAssertEqual(applied("a — b", [("a - b", "a + b")]).content, "a + b")
        XCTAssertEqual(applied("foo\u{A0}bar", [("foo bar", "foo baz")]).content, "foo baz")
    }

    func testAnyWhiteSpaceForWhiteSpace() {
        let base = "<div class=\"timer-content\">\n                <div class=\"timer-label\">Ready to focus</div>\n            </div>"
        let out = applied(base, [("    <div class=\"timer-label\">Ready to focus</div>", "    <div class=\"timer-label\">LET'S GO</div>")])
        XCTAssertEqual([out.applied, out.failed], [1, 0])
        XCTAssertTrue(out.content.contains("LET'S GO"))
        XCTAssertFalse(out.content.contains("Ready to focus"))
        XCTAssertEqual(applied("a { color: red;\n  font-weight: bold; }", [("color: red; font-weight: bold;", "color: blue;")]).content,
                       "a { color: blue; }")
        XCTAssertEqual(applied("x  y\nx y", [("x y", "Z")]).content, "x  y\nZ", "the exact place first")
    }

    func testDoubledBracketsAsOne() {
        let out = applied("<svg viewBox=\"0 0 10 10\">\n  <circle r=\"5\"/>\n</svg>",
                          [("<<svg viewBox=\"0 0 10 10\">", "<svg viewBox=\"0 0 20 20\">")])
        XCTAssertEqual([out.applied, out.failed], [1, 0])
        XCTAssertTrue(out.content.contains("viewBox=\"0 0 20 20\""))
    }

    func testPlacesCountInUTF16() {
        XCTAssertEqual(applied("😀 é “a” end", [("\"a\" end", "b")]).content, "😀 é b")
    }

    // MARK: Folding

    func testCreateAndUpdateAreVersions() {
        let (fold, refs) = fold([
            message("m1", [create("app", "v1 content", title: "App")]),
            message("m2", [], role: .user),
            message("m3", [update("app", [("v1", "v2")], title: "App v2")]),
        ])
        let versions = fold.artifact("app")?.versions ?? []
        XCTAssertEqual(versions.map(\.content), ["v1 content", "v2 content"])
        XCTAssertEqual(versions.map(\.change), [.create, .update])
        XCTAssertEqual(versions.map(\.number), [1, 2])
        XCTAssertEqual(versions[1].title, "App v2")
        XCTAssertEqual(versions[1].type, .html)
        XCTAssertEqual(versions[1].failedPairs, 0)
        XCTAssertEqual(refs["m1:p1"], ArtifactRef(identifier: "app", version: 1))
        XCTAssertEqual(refs["m3:p2"], ArtifactRef(identifier: "app", version: 2))
    }

    func testWritingAKnownNameAgainIsARewrite() {
        let (fold, _) = fold([message("m1", [create("app", "one")]), message("m2", [create("app", "two")])])
        XCTAssertEqual(fold.artifact("app")?.latest.change, .rewrite)
        XCTAssertEqual(fold.artifact("app")?.latest.content, "two")
    }

    func testWhileWrittenAndCutShort() {
        var (live, _) = fold([message("m1", [create("app", "stream", complete: false)], live: true)])
        XCTAssertEqual(live.latest.complete, false)
        (live, _) = fold([message("m1", [create("app", "stream", complete: false)])])
        XCTAssertEqual(live.latest.complete, true)
        XCTAssertEqual(live.latest.interrupted, true)
        (live, _) = fold([message("m1", [create("app", "partial", complete: false)]),
                          message("m3", [create("app", "fresh", complete: false)], live: true)])
        XCTAssertEqual(live.artifact("app")?.versions.map(\.interrupted), [true, false])
        XCTAssertEqual(live.artifact("app")?.versions.map(\.complete), [true, false])
    }

    func testAnUpdateOfNothingIsNotLinked() {
        let (fold, refs) = fold([message("m1", [update("ghost", [("a", "b")])])])
        XCTAssertTrue(fold.artifacts.isEmpty)
        XCTAssertEqual(refs["m1:p1"], ArtifactRef(identifier: "ghost", version: -1))
    }

    func testARenamedUpdateIsLinked() {
        let (fold, refs) = fold([message("m1", [create("green-button", "a green btn", title: "Green Button")]),
                                 message("m2", [update("blue-button", [("green", "blue")], title: "Blue Button")])])
        XCTAssertEqual(fold.artifacts.count, 1)
        XCTAssertEqual(fold.artifact("green-button")?.latest.content, "a blue btn")
        XCTAssertEqual(fold.artifact("green-button")?.latest.title, "Blue Button")
        XCTAssertEqual(refs["m2:p2"], ArtifactRef(identifier: "green-button", version: 2))
    }

    func testAnotherCaseThenTheLastWritten() {
        var (out, _) = fold([message("m1", [create("app", "alpha beta")]), message("m2", [update("App", [("alpha", "gamma")])])])
        XCTAssertEqual(out.artifacts.count, 1)
        XCTAssertEqual(out.artifact("app")?.latest.content, "gamma beta")
        (out, _) = fold([message("m1", [create("first", "one")]), message("m2", [create("second", "two")]),
                         message("m3", [update("ghost", [("two", "three")])])])
        XCTAssertEqual(out.artifact("first")?.versions.count, 1)
        XCTAssertEqual(out.artifact("second")?.latest.content, "three")
        (out, _) = fold([message("m1", [create("app", "alpha")]), message("m2", [create("chart", "bravo")]),
                         message("m3", [update("App", [("alpha", "gamma")])])])
        XCTAssertEqual(out.artifact("app")?.latest.content, "gamma")
        XCTAssertEqual(out.artifact("chart")?.versions.count, 1)
    }

    func testWithEarlierMessagesMissingAnUnknownUpdateIsNotGivenToTheLastWritten() {
        var fold = ArtifactFold()
        fold.whole = false
        fold.apply(message("m2", [create("other", "alpha")]))
        let ref = fold.apply(message("m3", [update("app", [("alpha", "gamma")])])).values.first
        XCTAssertEqual(ref, ArtifactRef(identifier: "app", version: -1))
        XCTAssertEqual(fold.artifact("other")?.versions.count, 1)
    }

    func testAChosenVersionStaysWhenEarlierOnesArrive() throws {
        let first = message("m1", [create("app", "one")])
        // An old reply keeps one version for each write.
        let shown = message("m2", [create("app", "two"), create("app", "three")])
        let partial = try XCTUnwrap(fold([shown]).0.artifact("app"))
        let pick = try XCTUnwrap(partial.pick(1))
        XCTAssertNil(partial.pick(2), "the latest is followed")
        let whole = try XCTUnwrap(fold([first, shown]).0.artifact("app"))
        XCTAssertEqual(whole.shown(pick).content, "two")
        XCTAssertEqual(whole.shown(pick).number, 2)
        XCTAssertEqual(whole.shown(nil).content, "three")
        // One that is not on the branch: the latest.
        XCTAssertEqual(fold([first]).0.artifact("app")?.shown(pick).content, "one")
    }

    func testAnArtifactClosedWhileWrittenStaysClosedWhenEarlierVersionsArrive() {
        let first = message("m1", [create("app", "one")])
        let live = message("m2", [create("app", "tw", complete: false)], live: true)
        var auto = AutoOpen()
        var partial = ChatItems()
        partial.apply(live)
        XCTAssertEqual(auto.next(partial, allowed: true), "app")
        var whole = ChatItems()
        whole.apply(first)
        whole.apply(live)
        XCTAssertNil(auto.next(whole, allowed: true))
    }

    func testUpdatesApplyWhileTheyArrive() {
        var (out, _) = fold([message("m1", [create("app", "alpha beta")]),
                             message("m2", [update("app", [("alpha", "gamma")], complete: false)], live: true)])
        XCTAssertEqual(out.latest.content, "gamma beta")
        XCTAssertFalse(out.latest.complete)
        (out, _) = fold([message("m1", [create("app", "alpha beta")]),
                         message("m2", [update("app", [("alpha", "gamma")], complete: false)])])
        XCTAssertEqual(out.latest.content, "gamma beta")
        XCTAssertTrue(out.latest.complete && out.latest.interrupted)
    }

    func testOnlyTheAssistantWrites() {
        XCTAssertTrue(fold([message("m1", [create("app", "x")], role: .user)]).0.artifacts.isEmpty)
    }

    func testAnUpdateWithNoPairsIsAFailedChange() {
        var (out, _) = fold([message("m1", [create("app", "hello")]), message("m2", [update("app", [])])])
        XCTAssertEqual(out.latest.content, "hello")
        XCTAssertEqual(out.latest.failedPairs, 1)
        (out, _) = fold([message("m1", [create("app", "hello")]), message("m2", [update("app", [], complete: false)], live: true)])
        XCTAssertEqual(out.latest.failedPairs, 0)
    }

    // MARK: One version for each reply

    private func turn(_ id: String, _ parts: [MessagePart], flagged: Bool = true) -> Message {
        message(id, parts, oneVersion: flagged)
    }

    func testAllWritesOfAReplyAreOneVersion() {
        let (fold, refs) = fold([turn("t1", [create("page", "<p>a</p>"), update("page", [("a", "b")]),
                                             update("page", [("b", "c")]), update("page", [("c", "d")])])])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.content), ["<p>d</p>"])
        XCTAssertEqual(fold.artifact("page")?.latest.change, .create)
        XCTAssertEqual(Set(refs.values), [ArtifactRef(identifier: "page", version: 1)])
    }

    func testOneVersionForEachReply() {
        let (fold, _) = fold([turn("t1", [create("page", "<p>a</p>"), update("page", [("a", "b")])]),
                              turn("t2", [update("page", [("b", "c")]), update("page", [("c", "d")])]),
                              turn("t3", [update("page", [("d", "e")])])])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.content), ["<p>b</p>", "<p>d</p>", "<p>e</p>"])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.messageID), ["t1", "t2", "t3"])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.change), [.create, .update, .update])
    }

    func testARewriteAfterAnUpdateInTheSameReply() {
        let (fold, _) = fold([turn("t0", [create("page", "<p>old</p>")]),
                              turn("t1", [update("page", [("old", "mid")]), create("page", "<p>whole new</p>")])])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.content), ["<p>old</p>", "<p>whole new</p>"])
        XCTAssertEqual(fold.artifact("page")?.latest.change, .rewrite)
    }

    func testFailedPairsAddUp() {
        let (fold, _) = fold([turn("t1", [create("page", "<p>a</p>"), update("page", [("nope", "x")]),
                                          update("page", [("missing", "y")])])])
        XCTAssertEqual(fold.latest.failedPairs, 2)
    }

    func testARegenerationIsAnotherVersionAndOldRepliesKeepOnePerWrite() {
        XCTAssertEqual(fold([turn("first", [create("page", "one")]), turn("again", [create("page", "two")])])
            .0.artifact("page")?.versions.count, 2)
        XCTAssertEqual(fold([turn("old", [create("page", "a"), update("page", [("a", "b")])], flagged: false)])
            .0.artifact("page")?.versions.map(\.content), ["a", "b"])
    }

    func testStillWrittenAndCutShortInOneVersion() {
        var (out, _) = fold([message("t1", [create("page", "<p>a</p>"), update("page", [("a", "par")], complete: false)],
                                     live: true, oneVersion: true)])
        XCTAssertEqual(out.artifacts.first?.versions.count, 1)
        XCTAssertFalse(out.latest.complete)
        (out, _) = fold([turn("t1", [create("page", "<p>a</p>"), update("page", [("a", "par")], complete: false)])])
        XCTAssertTrue(out.latest.interrupted)
    }

    func testSeparateArtifactsOfOneReply() {
        let (fold, _) = fold([turn("t1", [create("page", "<p>a</p>"), create("notes", "# n", type: "markdown"),
                                          update("page", [("a", "b")])])])
        XCTAssertEqual(fold.artifacts.map(\.identifier), ["page", "notes"])
        XCTAssertEqual(fold.artifact("page")?.latest.content, "<p>b</p>")
        XCTAssertEqual(fold.artifact("notes")?.versions.count, 1)
    }

    func testADeletedVersionKeepsItsNumber() {
        var deleted = create("page", "")
        deleted.deleted = true
        let (fold, _) = fold([message("m1", [deleted]), message("m2", [update("page", [("a", "b")])])])
        XCTAssertEqual(fold.artifact("page")?.versions.map(\.deleted), [true, false])
        // What it was built on is not given: the panel says so, and no change counts as failed.
        XCTAssertEqual(fold.artifact("page")?.latest.partial, true)
        XCTAssertEqual(fold.artifact("page")?.latest.failedPairs, 0)
    }

    private func gone() -> MessagePart {
        var part = create("page", "")
        part.deleted = true
        return part
    }

    func testAnUpdateOnADeletedVersionIsTheWholeTextTheServerSends() throws {
        for text in ["one two", ""] {
            var changed = update("page", [("a", "b")])
            changed.whole = text
            let (fold, _) = fold([message("m1", [gone()]), message("m2", [changed])])
            let latest = try XCTUnwrap(fold.artifact("page")?.latest)
            XCTAssertEqual(latest.content, text)
            XCTAssertEqual([latest.partial, latest.failedPairs > 0], [false, false])
        }
        var changed = update("page", [("a", "b")])
        changed.whole = "one two"
        // Later ones build on it, in the same reply and after it.
        let (same, _) = fold([message("m1", [gone()]),
                              message("m2", [update("page", [("x", "y")]), changed, update("page", [("two", "2")])], oneVersion: true),
                              message("m3", [update("page", [("one", "1")])])])
        XCTAssertEqual(same.artifact("page")?.versions.map(\.content), ["", "one 2", "1 2"])
        XCTAssertEqual(same.artifact("page")?.versions.map(\.partial), [false, false, false])
        XCTAssertEqual(same.artifact("page")?.latest.failedPairs, 0)
        let decoded = try decodeJSON(MessagePart.self, from: Data(#"{"id":"p","type":"artifact","whole":""}"#.utf8))
        XCTAssertEqual(decoded.whole, "")
    }

    // MARK: Hand edits

    func testAHandEditIsAVersionOnceAndAfterTheReply() throws {
        var first = message("m1", [create("doc", "one", type: "markdown", title: "Doc")])
        first.artifactEdits = [try decodeJSON(ArtifactHandEdit.self, from: Data(#"{"id":"e","identifier":"doc","content":"mine","beforeAssistant":true}"#.utf8)),
                               try decodeJSON(ArtifactHandEdit.self, from: Data(#"{"id":"x","identifier":"other","content":"lost"}"#.utf8))]
        let (fold, _) = fold([first, first])
        XCTAssertEqual(fold.artifacts.count, 1)
        // Folding the same message twice writes its part again, never the edit.
        XCTAssertEqual(fold.artifact("doc")?.versions.filter { $0.byUser }.map(\.content), ["mine"])
        XCTAssertEqual(fold.artifact("doc")?.versions[1].type, .markdown)
        XCTAssertEqual(fold.artifact("doc")?.versions[1].title, "Doc")
        XCTAssertEqual(fold.artifact("doc")?.versions[1].beforeAssistant, true)
    }

    func testADraftIsShownUntilItsPartIsThere() throws {
        func draft(_ command: String, _ content: String) throws -> ArtifactDraftUpdate {
            try decodeJSON(ArtifactDraftUpdate.self, from: Data(#"{"toolCallId":"t","command":"\#(command)","identifier":"a","artifactType":"md","title":"A","content":"\#(content)"}"#.utf8))
        }
        var items = ChatItems()
        let live = message("m1", [], live: true)
        items.apply(live)
        XCTAssertEqual(items.apply(draft: try draft("create", "he"), of: live), ArtifactRef(identifier: "a", version: 1))
        XCTAssertEqual(items.apply(draft: try draft("create", "hello"), of: live), ArtifactRef(identifier: "a", version: 1))
        XCTAssertEqual(items.artifact("a")?.latest.content, "hello")
        XCTAssertEqual(items.artifact("a")?.latest.type, .markdown)
        XCTAssertEqual(items.order, [.artifact("a")])
        XCTAssertNil(items.apply(draft: try draft("update", ""), of: live))
        XCTAssertNil(items.apply(draft: try draft("create", "x"), of: message("m1", [create("a", "x")])))
    }

    // MARK: Names

    func testKindsAndNames() {
        XCTAssertEqual(ArtifactKind.normalize("text/html"), .html)
        XCTAssertEqual(ArtifactKind.normalize("REACT"), .react)
        for name in ["table", "csv", "text/csv"] { XCTAssertEqual(ArtifactKind.normalize(name), .table) }
        XCTAssertEqual(ArtifactKind.normalize("slides"), .slides)
        XCTAssertEqual(ArtifactKind.normalize("deck"), .slides)
        XCTAssertEqual(ArtifactKind.normalize("something-else"), .code)
        XCTAssertEqual(ArtifactKind.normalize(nil), .code)
        func name(_ kind: ArtifactKind, _ language: String? = nil, _ content: String = "") -> String {
            artifactFileName(identifier: "my-app", kind: kind, language: language, content: content)
        }
        XCTAssertEqual(name(.html), "my-app.html")
        XCTAssertEqual(name(.code, "python"), "my-app.py")
        XCTAssertEqual(name(.code, "weird"), "my-app.txt")
        XCTAssertEqual(name(.mermaid), "my-app.mmd")
        XCTAssertEqual(name(.slides, nil, "# Hi\n\n---\n\n# There"), "my-app.md")
        XCTAssertEqual(name(.slides, nil, "<style></style><section>x</section>"), "my-app.html")
        XCTAssertEqual(name(.table), "my-app.csv")
        XCTAssertEqual(artifactFileName(identifier: "../../etc/pw", kind: .code, language: nil, content: ""), "_.._etc_pw.txt")
    }

    // MARK: Files

    func testFilesHaveVersionsAndAPlaceInTheList() throws {
        func run(_ files: String) throws -> ReplyUpdate {
            try decodeJSON(ReplyUpdate.self, from: Data(#"{"type":"codeExecution","id":"u","afterPart":0,"codeExecution":{"executionId":"x","files":\#(files)}}"#.utf8))
        }
        var first = message("m1", [create("page", "x")])
        first.updates = [try run(#"[{"name":"a.csv","fileId":"f","versionId":"v1","size":3}]"#)]
        var second = message("m2", [], oneVersion: true)
        second.updates = [try run(#"[{"name":"a.csv","fileId":"f","versionId":"v2"}]"#),
                          try run(#"[{"name":"a.csv","fileId":"f","versionId":"v3","size":9}]"#),
                          try run(#"[{"name":"b.pdf","uploaded":false}]"#)]
        var items = ChatItems()
        items.apply(first)
        items.apply(second)
        XCTAssertEqual(items.order, [.artifact("page"), .file("a.csv"), .file("b.pdf")])
        XCTAssertEqual(items.file("a.csv")?.versions.map(\.id), ["v1", "v3"], "one version for a reply")
        XCTAssertEqual(items.file("a.csv")?.latest.size, 9)
        XCTAssertEqual(items.file("b.pdf")?.latest.kept, false)
    }

    private func made(_ files: String) throws -> ReplyUpdate {
        try decodeJSON(ReplyUpdate.self, from: Data(#"{"type":"codeExecution","id":"u","afterPart":0,"codeExecution":{"executionId":"x","files":\#(files)}}"#.utf8))
    }

    func testAFileWrittenAgainInTheSameReplyIsSeenToChange() throws {
        var reply = message("m1", [], oneVersion: true)
        reply.updates = [try made(#"[{"name":"a.csv","fileId":"f","versionId":"v1","size":3}]"#)]
        var once = ChatItems()
        once.apply(reply)
        reply.updates.append(try made(#"[{"name":"a.csv","fileId":"f","versionId":"v1","size":3}]"#))
        var twice = ChatItems()
        twice.apply(reply)
        XCTAssertEqual(twice.file("a.csv")?.versions.count, 1)
        XCTAssertNotEqual(once.file("a.csv")?.latest, twice.file("a.csv")?.latest)
    }

    func testTheServersListKeepsTheOrderAndWhatItDoesNotHave() throws {
        func version(_ id: String, _ kept: Bool = true) -> MadeVersion {
            MadeVersion(id: id, fileID: kept ? "f" : nil, versionID: kept ? id : nil, messageID: "m", kept: kept)
        }
        let file = try decodeJSON(ConversationFile.self, from: Data(#"""
        {"id":"f","name":"a","versions":[{"id":"v1","name":"a","type":"text/plain","contentKey":"1"},
        {"id":"v2","name":"a","type":"text/plain","contentKey":"2","withheld":{"rule":"r"},"available":false}]}
        """#.utf8))
        // v3 was written after the list was read.
        let made = MadeFile(name: "a", versions: [version("v1"), version("made/m/a", false), version("v3")])
        let listed = made.listed(by: file)
        XCTAssertEqual(listed.versions.map(\.id), ["v1", "v2", "made/m/a", "v3"])
        XCTAssertEqual(listed.versions[1].withheld, true)
        XCTAssertEqual(listed.versions[1].kept, false)
    }

    func testOtherBranchesMakeTheNumbersDiffer() {
        let shared = message("m1", [create("a", "x", type: "markdown"), create("b", "y", type: "markdown")])
        let other = message("m2", [create("a", "z", type: "markdown")])
        let shown = message("m3", [])
        var items = ChatItems()
        items.apply(shared)
        items.elsewhere = ChatItems.identifiers(in: [shared, other, shown], outside: ["m1", "m3"])
        XCTAssertFalse(items.numbersMatch("a"))
        XCTAssertTrue(items.numbersMatch("b"))
        // The server refuses every save where another branch holds the same one.
        XCTAssertNil(items.editable("a"))
        XCTAssertTrue(items.heldElsewhere("a"))
        XCTAssertNotNil(items.editable("b"))
        XCTAssertFalse(items.heldElsewhere("b"))
        items.whole = false
        XCTAssertFalse(items.numbersMatch("b"))
    }

    func testHandEditCardsStandWhereTheyWereMade() throws {
        func edit(_ id: String, _ at: String, before: Bool = false) throws -> ArtifactHandEdit {
            try decodeJSON(ArtifactHandEdit.self, from: Data(#"{"id":"\#(id)","identifier":"a","content":"c","at":"\#(at)","beforeAssistant":\#(before)}"#.utf8))
        }
        func at(_ id: String, _ role: MessageRole, _ time: String, _ edits: [ArtifactHandEdit] = []) -> Message {
            var m = message(id, [], role: role)
            m.createdAt = time
            m.artifactEdits = edits
            return m
        }
        let placed = handEditPlacements([
            at("u1", .user, "2026-01-01T10:00:00Z"),
            at("a1", .assistant, "2026-01-01T10:00:01Z", [try edit("late", "2026-01-01T10:06:00Z"),
                                                          try edit("before", "2026-01-01T10:05:00Z", before: true)]),
            at("u2", .user, "2026-01-01T10:04:00Z"),
            at("a2", .assistant, "2026-01-01T10:05:30Z"),
        ])
        XCTAssertEqual(placed["u2"]?.map(\.edit.id), ["before"])
        XCTAssertEqual(placed["a2"]?.map(\.edit.id), ["late"])
    }
}

private extension ArtifactFold {
    var latest: ArtifactVersion { artifacts[artifacts.count - 1].latest }
}
