#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// Editing and saving an artifact, taking turns with the assistant.
@MainActor
final class ArtifactEditTests: APITestCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var held = false
        private var refuse = false
        private var saves: [String] = []
        private var signals: [String] = []
        var locked: Bool { get { read { held } } set { write { held = newValue } } }
        var conflicts: Bool { get { read { refuse } } set { write { refuse = newValue } } }
        var saved: [String] { read { saves } }
        var said: [String] { read { signals } }
        private func read<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
        private func write(_ body: () -> Void) { lock.lock(); defer { lock.unlock() }; body() }

        func handle(_ request: FakeCerea.Request) -> FakeCerea.Reply? {
            let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any]) ?? [:]
            if request.path.hasSuffix("/documents/editor") {
                write { signals.append(body["action"] as? String ?? "") }
                return .json("{\"locked\":\(locked)}")
            }
            if request.path.hasSuffix("/documents/versions") {
                if conflicts { return .json(#"{"code":"conflict","status":409}"#, status: 409, headers: []) }
                write { saves.append("\(body["baseVersion"] ?? "") \(body["content"] ?? "")") }
                return .json("{\"version\":\((body["baseVersion"] as? Int ?? 0) + 1),\"unchanged\":false}")
            }
            if request.path.contains("/slides/pptx") { return .init(headers: ["X-Export-Dropped: 2"], body: Data("PK".utf8)) }
            return nil
        }
    }

    private let server = Server()

    private func editor() -> DocumentEditor {
        let server = server
        routes { server.handle($0) }
        let version = ArtifactVersion(type: .markdown, title: "Doc", content: "one", change: .create, number: 1, messageID: "m1")
        return DocumentEditor(PageContext(client: client, engine: nil), conversation: "c", identifier: "doc", version: version)
    }

    func testSavingMakesTheNextVersion() async {
        let editor = editor()
        var changes = 0
        editor.changed = { changes += 1 }
        let unchanged = await editor.save()
        XCTAssertTrue(unchanged)
        XCTAssertEqual(server.saved, [])
        editor.text = "two"
        XCTAssertTrue(editor.dirty)
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(server.saved, ["1 two"])
        XCTAssertEqual([editor.base, changes], [2, 1])
        XCTAssertFalse(editor.dirty)
        let closed = await editor.close(saving: true)
        XCTAssertTrue(closed)
        XCTAssertEqual(server.said, ["close"])
    }

    func testTheAssistantsTurnSavesAndLocks() async {
        let editor = editor()
        editor.text = "typed"
        server.locked = true
        await editor.beat()
        XCTAssertEqual(editor.state, .locked)
        XCTAssertEqual(server.saved, ["1 typed"])
        XCTAssertEqual(server.said, ["beat", "ack"])
        server.locked = false
        await editor.beat()
        XCTAssertEqual(editor.state, .editing)
        // What the assistant wrote is shown when nothing is unsaved.
        editor.follow(ArtifactVersion(type: .markdown, title: "Doc", content: "theirs", change: .update, number: 3, messageID: "m3"))
        XCTAssertEqual([editor.text, "\(editor.base)", editor.message], ["theirs", "3", "m3"])
    }

    func testAChangeMadeMeanwhileKeepsWhatWasTyped() async {
        let editor = editor()
        editor.text = "mine"
        server.conflicts = true
        let saved = await editor.save()
        XCTAssertFalse(saved)
        XCTAssertEqual(editor.state, .conflict)
        XCTAssertEqual(editor.text, "mine")
        let closed = await editor.close(saving: true)
        XCTAssertFalse(closed, "not while it is unsaved")
        let newest = ArtifactVersion(type: .markdown, title: "Doc", content: "theirs", change: .update, number: 4, messageID: "m4")
        server.conflicts = false
        editor.keepMine(on: newest)
        let again = await editor.save()
        XCTAssertTrue(again)
        XCTAssertEqual(server.saved, ["4 mine"])
    }

    /// The server's own rule for saves (artifactEdits/store.ts): one version for each session, and a
    /// conflict unless the latest is what that session started on, or what its own save made.
    private final class Versions: @unchecked Sendable {
        private let lock = NSLock()
        private var contents = ["one"]
        private var sessions: [String: Int] = [:]
        private var keys: [String] = []
        private var fail = false
        private var holding = false
        private var log: [String] = []
        private var delay: TimeInterval = 0
        var failing: Bool { get { read { fail } } set { read { fail = newValue } } }
        var locked: Bool { get { read { holding } } set { read { holding = newValue } } }
        var slow: TimeInterval { get { read { delay } } set { read { delay = newValue } } }
        var all: [String] { read { contents } }
        var said: [String] { read { log } }
        var used: [String] { read { keys } }
        private var branches: [String] = []
        var leaves: [String] { read { branches } }
        func someoneElse(_ content: String) { read { contents.append(content) } }
        private func read<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

        func handle(_ request: FakeCerea.Request) -> FakeCerea.Reply? {
            let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any]) ?? [:]
            let key = body["key"] as? String ?? ""
            if request.path.hasSuffix("/documents/editor") {
                read { log.append(body["action"] as? String ?? "") }
                return .json("{\"locked\":\(locked)}")
            }
            guard request.path.hasSuffix("/documents/versions") else { return nil }
            Thread.sleep(forTimeInterval: slow)
            if let leaf = body["leafId"] as? String { read { branches.append(leaf) } }
            return read {
                if fail { return .json(#"{"code":"internal","status":500}"#, status: 500, headers: []) }
                let base = body["baseVersion"] as? Int ?? 0, content = body["content"] as? String ?? ""
                log.append("save \(base)" + (body["beforeAssistant"] as? Bool == true ? " before" : ""))
                keys.append(key)
                let own = sessions[key]
                let latest = contents.count
                if latest != (own != nil ? base + 1 : base), latest != base {
                    return .json(#"{"code":"conflict","status":409}"#, status: 409, headers: [])
                }
                if let own {
                    contents[own - 1] = content
                } else if contents[latest - 1] != content {
                    contents.append(content)
                    sessions[key] = contents.count
                }
                return .json("{\"version\":\(contents.count),\"unchanged\":false}")
            }
        }
    }

    private func editor(_ versions: Versions) -> (DocumentEditor, PageContext) {
        routes { versions.handle($0) }
        let version = ArtifactVersion(type: .markdown, title: "Doc", content: "one", change: .create, number: 1, messageID: "m1")
        let context = PageContext(client: client, engine: nil)
        return (DocumentEditor(context, conversation: "c", identifier: "doc", version: version), context)
    }

    private func version(_ number: Int, _ content: String) -> ArtifactVersion {
        ArtifactVersion(type: .markdown, title: "Doc", content: content, change: .update, number: number, messageID: "m\(number)")
    }

    func testAnOpenGridIsUnsavedAndGoesWithTheEdit() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.text = "| a |\n|---|\n| 1 |"
        _ = await editor.save()
        editor.editTable(try XCTUnwrap(MarkdownTable.at(0, in: editor.text)))
        XCTAssertFalse(editor.dirty)
        let grid = try XCTUnwrap(editor.grid)
        grid.rows[1].cells[grid.columns[0].id] = "2"
        XCTAssertTrue(editor.dirty)
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(versions.all.last, "| a |\n|---|\n| 2 |")
        XCTAssertFalse(grid.changed, "it goes on from what it wrote")
        // The text is another one: the grid stays, and so does the edit.
        grid.rows[1].cells[grid.columns[0].id] = "3"
        editor.text = "gone"
        let kept = await editor.save()
        XCTAssertFalse(kept)
        XCTAssertTrue(editor.dirty)
        XCTAssertNotNil(editor.grid)
    }

    private func picture() throws -> URL {
        let folder = URL(fileURLWithPath: dir + "/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]).write(to: file)
        return file
    }

    private func servePictures(_ versions: Versions, fails: Bool = false) {
        routes { r in
            if r.route.hasSuffix("/documents/pictures") {
                return fails ? .json(#"{"code":"internal","status":500}"#, status: 500)
                    : .json(#"{"ref":"cerea-file:abc"}"#, status: 201)
            }
            if r.route.hasPrefix("/uploads") {
                let tus = ["Tus-Resumable: 1.0.0"]
                if r.method == "POST" { return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/up1"]) }
                if r.method == "PATCH" { return .init(status: 204, headers: tus + ["Upload-Offset: 12"]) }
                return .json(#"{"id":"up1","name":"shot.png","type":"image/png","size":12,"offset":12,"state":"ready"}"#)
            }
            return versions.handle(r)
        }
    }

    func testASaveWaitsForAPictureOnItsWayAndTheFileTheAppMadeGoes() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        servePictures(versions)
        let file = try picture()
        editor.insertPicture(file: file, name: "shot.png", temporary: true)
        XCTAssertTrue(editor.dirty)
        let saved = await editor.save()
        XCTAssertTrue(saved, "\(String(describing: editor.pictureProblem))")
        XCTAssertTrue(versions.all.last?.contains("![shot](cerea-file:abc)") == true, "\(versions.all)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testWhatIsDiscardedWhileAPictureIsOnItsWayIsNotSaved() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        servePictures(versions)
        editor.text = "thrown away"
        editor.insertPicture(file: try picture(), name: "shot.png")
        async let saving = editor.save()
        await Task.yield()
        _ = await editor.close(saving: false)
        let saved = await saving
        XCTAssertFalse(saved)
        XCTAssertEqual(versions.all, ["one"])
    }

    func testTwoSavesThatWaitForAPictureMakeOneVersion() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        servePictures(versions)
        editor.insertPicture(file: try picture(), name: "shot.png")
        async let first = editor.save()
        async let second = editor.save()
        let both = await [first, second]
        XCTAssertEqual(both, [true, true])
        XCTAssertEqual(versions.all.count, 2)
    }

    func testAPictureThatCannotBeAddedIsSaid() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        servePictures(versions, fails: true)
        editor.insertPicture(file: try picture(), name: "shot.png")
        _ = await editor.save()
        XCTAssertNotNil(editor.pictureProblem)
        XCTAssertEqual(editor.text, "one")
    }

    func testASecondSaveDoesNotOverwriteSomeoneElses() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.text = "first"
        let first = await editor.save()
        XCTAssertTrue(first)
        editor.text = "second"
        let again = await editor.save()
        XCTAssertTrue(again, "its own save is no conflict")
        XCTAssertEqual(versions.all, ["one", "second"])
        versions.someoneElse("theirs")
        editor.text = "third"
        let refused = await editor.save()
        XCTAssertFalse(refused)
        XCTAssertEqual(editor.state, .conflict)
        XCTAssertEqual(versions.all, ["one", "second", "theirs"])
        editor.keepMine(on: version(3, "theirs"))
        let kept = await editor.save()
        XCTAssertTrue(kept)
        XCTAssertEqual(versions.all, ["one", "second", "theirs", "third"])
        XCTAssertNotEqual(versions.used.first, versions.used.last, "a new base is a new session")
    }

    func testAnotherVersionTakenOverStartsANewSession() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.text = "mine"
        _ = await editor.save()
        let key = editor.key
        versions.someoneElse("theirs")
        editor.follow(version(3, "theirs"))
        XCTAssertNotEqual(editor.key, key)
        editor.text = "more"
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(versions.all, ["one", "mine", "theirs", "more"])
    }

    func testAVersionTakenOverBringsTheBranchShownThen() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        versions.someoneElse("theirs")
        editor.follow(version(2, "theirs"), leaf: "a5")
        editor.text = "more"
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(versions.leaves, ["a5"])
    }

    func testTheHandOverAlwaysAcknowledges() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.text = "typed"
        versions.locked = true
        versions.failing = true
        await editor.beat()
        XCTAssertTrue(editor.held, "nothing can be typed")
        XCTAssertEqual(versions.said, ["beat", "ack"])
        XCTAssertTrue(editor.dirty)
        versions.locked = false
        versions.failing = false
        await editor.beat()
        XCTAssertFalse(editor.held)
        versions.locked = true
        await editor.beat()
        XCTAssertEqual(Array(versions.said.suffix(3)), ["beat", "save 1 before", "ack"])
        XCTAssertEqual(editor.state, .locked)
    }

    func testASecondSaveWaitsForTheOneUnderWay() async {
        let versions = Versions()
        versions.slow = 0.2
        let (editor, _) = editor(versions)
        editor.text = "a"
        async let first = editor.save()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(editor.state, .saving)
        editor.text = "b"
        let second = await editor.save()
        let one = await first
        XCTAssertTrue(second)
        XCTAssertFalse(one, "more was typed by then")
        XCTAssertEqual(versions.all, ["one", "b"])
        XCTAssertFalse(editor.dirty)
    }

    func testAnEditOfADeletedChatIsNotKept() async {
        let versions = Versions()
        versions.failing = true
        let (editor, _) = editor(versions)
        let edits = UnsavedEdits()
        editor.text = "typed"
        _ = await edits.leave(editor).value
        XCTAssertTrue(edits.hasUnsaved)
        // The chat was deleted meanwhile.
        routes { _ in Scripted.problem(404, "not_found") }
        let all = await edits.saveAll()
        XCTAssertTrue(all)
        XCTAssertFalse(edits.hasUnsaved)
    }

    /// A proxy whose Cerea is starting answers 404 too, and Cerea does for a version it lacks.
    func testAnEditIsKeptUnlessTheChatItselfIsGone() async {
        let versions = Versions()
        versions.failing = true
        let (editor, _) = editor(versions)
        let edits = UnsavedEdits()
        editor.text = "typed"
        _ = await edits.leave(editor).value
        routes { _ in .init(status: 404, headers: ["Content-Type: text/plain"], body: Data("404 page not found".utf8)) }
        var all = await edits.saveAll()
        XCTAssertFalse(all)
        XCTAssertTrue(edits.hasUnsaved)
        routes { request in
            request.path.contains("/artifacts/") ? Scripted.problem(404, "not_found") : Scripted.problem(503, "unavailable")
        }
        all = await edits.saveAll()
        XCTAssertFalse(all)
        XCTAssertEqual(editor.text, "typed")
    }

    func testAfterAnotherSignInTheEditIsSavedWithIt() async {
        let versions = Versions()
        let (editor, context) = editor(versions)
        let kept = UnsavedEdits()
        editor.text = "typed"
        context.close()
        let refused = await editor.save()
        XCTAssertFalse(refused)
        // The one on screen.
        editor.rebind(PageContext(client: client, engine: nil))
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(versions.all, ["one", "typed"])

        // One kept meanwhile is saved too, without being opened again.
        let others = Versions()
        let (left, old) = self.editor(others)
        left.text = "left"
        old.close()
        _ = await kept.leave(left).value
        XCTAssertTrue(kept.hasUnsaved)
        kept.rebind(PageContext(client: client, engine: nil))
        let all = await kept.saveAll()
        XCTAssertTrue(all)
        XCTAssertEqual(others.all, ["one", "left"])
    }

    func testWhoStopsWaitingStopsTheSaveUnderWay() async {
        let versions = Versions()
        versions.slow = 3
        let (editor, _) = editor(versions)
        editor.text = "a"
        let first = Task { await editor.save() }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.state, .saving)
        let second = Task { await editor.save() }
        try? await Task.sleep(for: .milliseconds(100))
        let started = Date()
        second.cancel()
        let saved = await second.value
        XCTAssertFalse(saved)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        _ = await first.value
        XCTAssertTrue(editor.dirty)
    }

    func testWhatIsStillTypedCountsAndIsSaved() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.pending = { [unowned editor] in editor.text = "cell" }
        XCTAssertTrue(editor.dirty)
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(versions.all, ["one", "cell"])
        XCTAssertFalse(editor.dirty)
    }

    /// As the formatted editor does: what it holds comes only when it is asked, and takes a moment.
    func testASaveAsksTheViewForWhatItHolds() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.holding = true
        editor.collect = { [weak editor] in
            try? await Task.sleep(for: .milliseconds(20))
            editor?.text = "from the page"
            editor?.holding = false
        }
        XCTAssertTrue(editor.dirty)
        async let first = editor.save()
        async let second = editor.save()
        let both = await [first, second]
        XCTAssertEqual(both, [true, true])
        XCTAssertEqual(versions.all, ["one", "from the page"])
        XCTAssertFalse(editor.dirty)
    }

    /// Typed words that never arrived keep the edit unsaved, and the assistant's version doesn't replace them.
    func testWordsAViewStillHoldsKeepTheEditUnsaved() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.collect = {}
        editor.holding = true
        let saved = await editor.save()
        XCTAssertFalse(saved)
        editor.follow(version(3, "theirs"))
        XCTAssertEqual(editor.state, .conflict)
        XCTAssertEqual(editor.text, "one")
        _ = await editor.close(saving: false)
        XCTAssertNil(editor.collect)
        XCTAssertFalse(editor.dirty)
    }

    /// A save that could not get the words says so until they arrive, and pictures wait for them.
    func testWordsThatHaveNotArrivedAreSaidAndNothingIsPutUnderThem() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        editor.collect = {}
        editor.holding = true
        editor.keep(DocumentEditor.Picture(alt: "shot", reference: "cerea-file:abc"))
        let saved = await editor.save()
        XCTAssertFalse(saved)
        XCTAssertTrue(editor.unread)
        XCTAssertEqual(editor.text, "one", "a changed text would replace the page that holds the words")
        XCTAssertEqual(editor.arrived.count, 1)
        editor.holding = false
        XCTAssertFalse(editor.unread)
        editor.takePending()
        XCTAssertTrue(editor.text.contains("![shot](cerea-file:abc)"))
        XCTAssertTrue(editor.arrived.isEmpty)
    }

    func testAViewHearsThatTheEditEnded() async {
        let (editor, _) = editor(Versions())
        var ended = 0
        editor.whenClosed { ended += 1 }
        _ = await editor.close(saving: false)
        XCTAssertEqual(ended, 1)
        editor.keep(DocumentEditor.Picture(alt: "late", reference: "cerea-file:abc"))
        XCTAssertTrue(editor.arrived.isEmpty)
    }

    func testLeavingWaitsForWhatTheViewHolds() async {
        let versions = Versions()
        let (editor, _) = editor(versions)
        let edits = UnsavedEdits()
        editor.collect = { [weak editor] in
            try? await Task.sleep(for: .milliseconds(20))
            editor?.text = "typed"
        }
        let left = await edits.leave(editor).value
        XCTAssertTrue(left)
        XCTAssertEqual(versions.all, ["one", "typed"])
    }

    func testAPictureForAViewIsStoredAndHandedToIt() async throws {
        let versions = Versions()
        let (editor, _) = editor(versions)
        servePictures(versions)
        var placed: Result<String, LiveProblem>?
        await editor.uploadPicture(file: try picture(), name: "shot.png") { result in
            XCTAssertTrue(editor.dirty, "unsaved until it is in the text")
            placed = result
        }
        XCTAssertEqual(placed, .success("cerea-file:abc"))
        XCTAssertEqual(editor.adding, 0)
        XCTAssertTrue(editor.arrived.isEmpty)
    }

    func testAnEditThatCouldNotBeSavedIsKept() async {
        let versions = Versions()
        versions.failing = true
        let (editor, context) = editor(versions)
        let edits = UnsavedEdits()
        editor.text = "typed"
        let left = await edits.leave(editor).value
        XCTAssertFalse(left)
        XCTAssertTrue(edits.hasUnsaved)
        let all = await edits.saveAll()
        XCTAssertFalse(all)
        let back = edits.take(conversation: "c", identifier: "doc", context: context)
        XCTAssertTrue(back === editor)
        XCTAssertEqual(back?.text, "typed")
        XCTAssertFalse(edits.hasUnsaved)
        versions.failing = false
        let saved = await edits.leave(editor).value
        XCTAssertTrue(saved)
        XCTAssertFalse(edits.hasUnsaved)
        XCTAssertNil(edits.take(conversation: "c", identifier: "doc", context: context))
        XCTAssertEqual(versions.all, ["one", "typed"])
    }

    func testAPowerPointSaysWhatWasLeftOut() async throws {
        _ = editor()
        let answer = try await client.slidesPowerPoint(content: "# a")
        XCTAssertEqual(answer.dropped, 2)
        XCTAssertEqual(answer.0, Data("PK".utf8))
    }

    func testAVersionOpensItselfOnce() {
        var items = ChatItems()
        var part = MessagePart(id: "p", type: .artifact, text: "a", complete: false)
        part.identifier = "doc"; part.artifactType = "markdown"
        let writing = Message(id: "m", role: .assistant, parts: [part], status: .running)
        items.apply(writing)
        var auto = AutoOpen()
        XCTAssertEqual(auto.next(items, allowed: true), "doc")
        XCTAssertNil(auto.next(items, allowed: true), "closed stays closed")
        var narrow = AutoOpen()
        XCTAssertNil(narrow.next(items, allowed: false))
        XCTAssertNil(narrow.next(items, allowed: true), "once for a version")
        XCTAssertNil(items.editable("doc"), "not while it is written")
    }
}
#endif
