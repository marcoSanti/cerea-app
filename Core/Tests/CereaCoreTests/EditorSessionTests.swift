#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// What goes between the formatted editor's page and the edit, with a page that stands in for it.
@MainActor
final class EditorSessionTests: APITestCase {
    private final class Page: EditorPageHandle {
        var loaded = true
        var dead = false
        var closed = false
        var doc = 0
        var seq = 0
        var readOnly = false
        /// What the editor holds.
        var markdown = ""
        /// False: a flush and `pictureAdded` get no answer.
        var answers = true
        var diesWhenAsked = false
        /// What the app hears when the page's process ends while it is asked.
        var died: (@MainActor () -> Void)?
        /// Whether it puts a picture in when given its reference.
        var places = true
        var said: [String] = []

        func open(doc: Int, markdown: String, readOnly: Bool) {
            self.doc = doc
            self.markdown = markdown
            self.readOnly = readOnly
        }
        func setReadonly(_ value: Bool) { readOnly = value }
        func next() -> Int { seq += 1; return seq }
        func flush() async -> (doc: Int, seq: Int, markdown: String)? {
            if diesWhenAsked {
                // An answer takes a moment.
                try? await Task.sleep(for: .milliseconds(20))
                dead = true
                died?()
            }
            guard answers, !dead else { return nil }
            return (doc, next(), markdown)
        }
        func pictureAdded(_ id: Int, reference: String) async -> Bool? {
            said.append("added \(id)")
            if places { markdown += "![](\(reference))" }
            return answers ? places : nil
        }
        func pictureElsewhere(_ id: Int) { said.append("elsewhere \(id)") }
        func pictureFailed(_ id: Int) { said.append("failed \(id)") }
        func close() { closed = true; dead = true }
    }

    private func editor(_ content: String = "one") -> DocumentEditor {
        routes { r in
            if r.route.hasSuffix("/documents/pictures") { return .json(#"{"ref":"cerea-file:abc"}"#, status: 201) }
            if r.route.hasPrefix("/uploads") {
                let tus = ["Tus-Resumable: 1.0.0"]
                if r.method == "POST" { return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/up1"]) }
                if r.method == "PATCH" { return .init(status: 204, headers: tus + ["Upload-Offset: 12"]) }
                return .json(#"{"id":"up1","name":"shot.png","type":"image/png","size":12,"offset":12,"state":"ready"}"#)
            }
            return nil
        }
        let version = ArtifactVersion(type: .markdown, title: "Doc", content: content, change: .create, number: 1, messageID: "m1")
        return DocumentEditor(PageContext(client: client, engine: nil), conversation: "c", identifier: "doc", version: version)
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])

    private func until(_ what: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where !what() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(what(), file: file, line: line)
    }

    /// A view with its page, the document shown.
    private func shown(_ editor: DocumentEditor, _ made: Page? = nil) async -> (EditorSession, Page) {
        let page = made ?? Page()
        let session = EditorSession()
        session.uploads = true
        session.start(editor, locked: false, retry: .milliseconds(10), make: { page })
        await until { page.doc > 0 }
        session.receive(.ready(doc: page.doc))
        XCTAssertTrue(session.ready)
        return (session, page)
    }

    private func type(_ text: String, _ session: EditorSession, _ page: Page) {
        page.markdown = text
        session.receive(.pending(doc: page.doc, seq: page.next()))
    }

    func testAViewThatLeavesTakesTheWordsAndClosesThePage() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        type("one two", session, page)
        XCTAssertTrue(editor.holding)
        session.retire()
        await until { page.closed }
        XCTAssertEqual(editor.text, "one two")
        XCTAssertFalse(editor.holding)
        XCTAssertFalse(editor.lostWords)
    }

    func testAPageThatDoesNotAnswerIsKeptAndAsked() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        type("one two", session, page)
        page.answers = false
        session.retire()
        await editor.collectPending()
        XCTAssertTrue(editor.holding)
        XCTAssertFalse(page.closed)
        page.answers = true
        await editor.collectPending()
        XCTAssertEqual(editor.text, "one two")
        XCTAssertTrue(page.closed)
        XCTAssertFalse(editor.holding)
    }

    func testTypingElsewhereAfterAPageThatDidNotAnswerGivesItsWordsUp() async {
        for pending in [true, false] {
            let editor = editor()
            let (session, page) = await shown(editor)
            if pending { type("one two", session, page) }
            page.answers = false
            session.retire()
            await editor.collectPending()
            XCTAssertTrue(editor.holding)
            // The Markdown is typed in.
            editor.text = "one, typed elsewhere"
            await editor.collectPending()
            XCTAssertFalse(editor.holding)
            XCTAssertTrue(page.closed)
            XCTAssertEqual(editor.lostWords, pending)
            XCTAssertEqual(editor.text, "one, typed elsewhere")
        }
    }

    func testGoingOnWithoutTheWords() async {
        // A page that left the screen.
        let editor = editor()
        let (first, page) = await shown(editor)
        type("one two", first, page)
        page.answers = false
        first.retire()
        // The view that comes next waits for them.
        let second = EditorSession(), next = Page()
        second.start(editor, locked: false, retry: .milliseconds(10), make: { next })
        await until { second.waiting }
        XCTAssertEqual(next.doc, 0)
        XCTAssertTrue(editor.unread)
        editor.goOnWithoutHeld()
        await until { next.doc > 0 }
        XCTAssertTrue(page.closed)
        XCTAssertFalse(editor.holding)
        XCTAssertTrue(editor.lostWords)
        XCTAssertFalse(next.closed)

        // The page on the screen.
        let other = self.editor()
        let (session, shownPage) = await shown(other)
        var why: [EditorSession.Failure] = []
        session.failed = { why.append($0) }
        type("one two", session, shownPage)
        shownPage.answers = false
        await other.collectPending()
        other.goOnWithoutHeld()
        XCTAssertEqual(why, [.stopped])
        XCTAssertTrue(shownPage.closed)
        XCTAssertFalse(other.holding)
        XCTAssertTrue(other.lostWords)
    }

    func testWordsTypedWhileTheDocumentWasReplacedAreSaidLost() async {
        // Said before the new document was opened, and after it.
        for early in [true, false] {
            let editor = editor()
            let (session, page) = await shown(editor)
            let old = page.doc
            editor.text = "theirs"
            if early { type("one!", session, page) }
            session.show(editor.text)
            if !early { session.receive(.pending(doc: old, seq: page.next())) }
            XCTAssertEqual(page.markdown, "theirs")
            XCTAssertFalse(editor.holding)
            XCTAssertTrue(editor.lostWords)
        }
        let editor = editor()
        let (session, page) = await shown(editor)
        editor.text = "theirs"
        session.show(editor.text)
        XCTAssertFalse(editor.lostWords, "nothing was typed")
        XCTAssertEqual(page.markdown, "theirs")
    }

    func testAPageThatEndsWhileItsViewLeaves() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        // Nothing was said to be waiting, which proves nothing.
        page.diesWhenAsked = true
        session.retire()
        await editor.collectPending()
        XCTAssertTrue(editor.lostWords)
        XCTAssertFalse(editor.holding)

        let other = self.editor()
        let (kept, silent) = await shown(other)
        type("one two", kept, silent)
        silent.answers = false
        kept.retire()
        await other.collectPending()
        silent.dead = true
        kept.stopped()
        XCTAssertTrue(other.lostWords)
        XCTAssertFalse(other.holding)
    }

    func testASaveUnderWhichWordsAreLostDoesNotCloseTheEditor() async {
        for typed in [true, false] {
            // On the screen: the process ends while the save asks the page.
            let editor = editor()
            let (session, page) = await shown(editor)
            if typed { type("one two", session, page) }
            page.diesWhenAsked = true
            page.died = { session.stopped() }
            let saved = await editor.save()
            XCTAssertEqual(saved, !typed)
            XCTAssertEqual(editor.lostWords, typed)
            XCTAssertFalse(editor.holding)
            // It is said now: the next one closes.
            let again = await editor.save()
            XCTAssertTrue(again)
        }
        // A view that left, saved by the list of kept edits, as at quitting.
        let editor = editor()
        let (session, page) = await shown(editor)
        type("one two", session, page)
        page.diesWhenAsked = true
        let kept = UnsavedEdits()
        session.retire()
        let first = await kept.leave(editor).value
        XCTAssertFalse(first)
        XCTAssertTrue(editor.lostWords)
        let all = await kept.saveAll()
        XCTAssertTrue(all)
    }

    func testLockingTakesWhatIsHeld() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        type("one two", session, page)
        session.lock(true)
        XCTAssertTrue(page.readOnly)
        await until { editor.text == "one two" }
    }

    func testAPictureThatArrivesAfterALockIsKept() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        session.lock(true)
        session.receive(.picture(id: 1, name: "shot.png", data: png))
        await until { !editor.arrived.isEmpty }
        XCTAssertEqual(page.said, ["elsewhere 1"])
        XCTAssertEqual(editor.arrived.map(\.reference), ["cerea-file:abc"])
    }

    func testPicturesArePlacedInTheOrderTheyCame() async {
        let editor = editor()
        let (session, page) = await shown(editor)
        for id in 1...4 { session.receive(.picture(id: id, name: "shot.png", data: png)) }
        await until { page.said.count == 4 }
        XCTAssertEqual(page.said, ["added 1", "added 2", "added 3", "added 4"])
        XCTAssertTrue(editor.arrived.isEmpty)
    }

    func testAPictureWithoutAClearAnswerIsNotPlacedTwice() async {
        for places in [true, false] {
            let editor = editor()
            let (session, page) = await shown(editor)
            page.places = places
            page.answers = false
            session.receive(.picture(id: 1, name: "shot.png", data: png))
            await until { page.said.contains("elsewhere 1") && editor.adding == 0 }
            XCTAssertTrue(editor.holding)
            // It answers later, and the pictures that wait are placed.
            page.answers = true
            await editor.collectPending()
            XCTAssertEqual(editor.text.components(separatedBy: "cerea-file:abc").count - 1, 1, editor.text)
        }
    }

    func testADocumentTooLongIsLeftToTheMarkdown() async {
        let editor = editor(String(repeating: "x", count: EditorPage.longest + 1))
        let session = EditorSession()
        var why: [EditorSession.Failure] = []
        session.failed = { why.append($0) }
        session.start(editor, locked: false, make: { Page() })
        XCTAssertEqual(why, [.tooLong])
        XCTAssertNil(editor.collect)
    }
}
#endif
