#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// A project on the fake server, as far as the pages change it.
private final class FakeProject: @unchecked Sendable {
    private let lock = NSLock()
    private var fields: [String: Any] = [
        "id": "p1", "name": "Grant", "description": "", "instructions": "Be brief.", "role": "owner",
        "retrievalLimit": 6, "indexPastChats": false, "knowledgeBaseIds": [String](), "members": [Any](),
        "permissions": ["change": true, "delete": true, "share": true, "addFiles": true, "addNotes": true],
    ]
    private var files: [[String: Any]] = []
    /// Reads of the file list before a pending file is ready.
    var readsUntilReady = 1
    private(set) var patches: [[String: Any]] = []
    private(set) var deleted: [String] = []

    func set(_ key: String, _ value: Any) { locked { fields[key] = value } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private static func json(_ object: Any) -> FakeCerea.Reply {
        .json(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        locked {
            if r.route.hasPrefix("/uploads") {
                let tus = ["Tus-Resumable: 1.0.0"]
                if r.method == "POST" { return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/up1"]) }
                if r.method == "PATCH" { return .init(status: 204, headers: tus + ["Upload-Offset: 5"]) }
                return .json(#"{"id":"up1","name":"notes.txt","type":"text/plain","size":5,"offset":5,"state":"ready"}"#)
            }
            guard r.route == "/projects" || r.route.hasPrefix("/projects/") else { return nil }
            switch (r.method, r.route) {
            case ("GET", "/projects"): return Self.json(["items": deleted.contains("p1") ? [] : [fields]])
            case ("GET", "/projects/p1"): return Self.json(fields)
            case ("PATCH", "/projects/p1"):
                let patch = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any] ?? [:]
                patches.append(patch)
                fields.merge(patch) { $1 }
                return Self.json(fields)
            case ("DELETE", "/projects/p1"):
                deleted.append("p1")
                return .init(status: 204)
            case ("GET", "/projects/p1/files"):
                if readsUntilReady == 0 { files = files.map { $0.merging(["status": "ready"]) { $1 } } }
                readsUntilReady -= 1
                return Self.json(["items": files, "usedChars": 0, "maxPinnedChars": 100, "maxFiles": 2, "maxFileBytes": 10])
            case ("POST", "/projects/p1/files"):
                let file: [String: Any] = ["id": "f1", "name": "notes.txt", "status": "pending"]
                files.append(file)
                return Self.json(["file": file])
            default: return nil
            }
        }
    }
}

final class ProjectsTests: EngineTestCase {
    private let project = FakeProject()

    private func context(revision: Int = 2) async -> PageContext {
        fake.set { [chats, project] server in
            server.routes = { r in project.handle(r) ?? chats.handle(r) }
        }
        await signIn()
        engine.pages!.revision = revision
        return engine.pages!
    }

    func testSavingSendsOnlyWhatChangedAndKeepsOthersChanges() async throws {
        let model = ProjectModel(await context(), id: "p1")
        await model.load()
        XCTAssertEqual(model.draft.instructions, "Be brief.")
        XCTAssertFalse(model.dirty)
        model.draft.name = "  Grant 2027 "
        XCTAssertTrue(model.dirty)
        // Changed elsewhere meanwhile.
        project.set("instructions", "Be long.")
        await model.save()
        XCTAssertEqual(project.patches.count, 1)
        XCTAssertEqual(Array(project.patches[0].keys), ["name"])
        XCTAssertEqual(project.patches[0]["name"] as? String, "Grant 2027")
        XCTAssertEqual(model.draft.instructions, "Be long.")
        XCTAssertFalse(model.dirty)
        model.draft.name = ""
        XCTAssertFalse(model.draft.valid)
        model.discard()
        XCTAssertEqual(model.draft.name, "Grant 2027")
    }

    func testOnlyWhatTheServerTakesIsOffered() async throws {
        project.set("permissions", ["change": false, "addNotes": true])
        let model = ProjectModel(await context(), id: "p1")
        await model.load()
        XCTAssertTrue(model.canAddNotes)
        XCTAssertFalse(model.canAddFiles)
    }

    func testOnlyOwnedProjectsAreChosenAndCounted() async throws {
        let model = ProjectsModel(await context())
        await model.load()
        let own = model.list.items[0]
        var shared = own
        shared.id = "p2"; shared.role = "member"
        model.list.items = [own, shared]
        model.pick(own, range: false)
        model.pick(shared, range: false)
        model.pick(shared, range: true)
        XCTAssertEqual(model.chosen.map(\.id), ["p1"])
        XCTAssertEqual(model.picked.count, 1)
    }

    func testAnOldServerOffersTheNameAndTheChatsOnly() async throws {
        let model = ProjectModel(await context(revision: 1), id: "p1")
        await model.load()
        XCTAssertEqual(model.name, "Grant")
        XCTAssertNil(model.detail)
        XCTAssertFalse(model.canManage)
        XCTAssertEqual(model.phase, .loaded)
    }

    func testAFileIsUploadedAddedAndFollowedUntilReady() async throws {
        let pages = await context()
        let files = ProjectFilesModel(pages, project: "p1", sleep: { _ in })
        await files.load()
        project.readsUntilReady = 1
        let small = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("notes-\(UUID().uuidString).txt")
        let large = small.deletingPathExtension().appendingPathExtension("big")
        try Data("hello".utf8).write(to: small)
        try Data(repeating: 1, count: 11).write(to: large)
        defer { try? FileManager.default.removeItem(at: small); try? FileManager.default.removeItem(at: large) }
        files.add([large, URL(fileURLWithPath: NSTemporaryDirectory()), small])
        await files.adder.finished()
        XCTAssertEqual(files.adder.items.map(\.failure), [.tooLarge(10), .folder])
        XCTAssertEqual(files.items.map(\.id), ["f1"])
        XCTAssertTrue(files.preparing)
        await files.follow()
        XCTAssertEqual(files.items.first?.status.known, .ready)
    }

    func testAnUploadAndWhatIsTypedOutliveThePage() async throws {
        let pages = await context()
        let small = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kept-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: small)
        defer { try? FileManager.default.removeItem(at: small) }
        // The page holds its models only while it is shown.
        var shown: ProjectFilesModel? = pages.projectFiles("p1")
        shown?.add([small])
        pages.projectNotes("p1").draft = "half a note"
        pages.project("p1").draft.name = "half a name"
        weak var held = shown
        shown = nil
        await held?.adder.finished()
        XCTAssertEqual(pages.projectFiles("p1").items.map(\.id), ["f1"])
        XCTAssertEqual(pages.projectNotes("p1").draft, "half a note")
        XCTAssertEqual(pages.project("p1").draft.name, "half a name")
        engine.signOut()
        XCTAssertNil(held)
    }

    func testMoreFilesThanThereIsRoomForAreRefused() async throws {
        let adder = FileAdder(await context()) { _ in nil }
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("room-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        adder.take([file, file], maxBytes: 100, room: 1)
        await adder.finished()
        XCTAssertEqual(adder.items.map(\.failure), [.tooMany(1)])
    }

    func testOnlyOwnedProjectsAreDeleted() async throws {
        let model = ProjectsModel(await context())
        await model.load()
        await model.delete(["p1", "nobody"], keepChats: true)
        XCTAssertEqual(project.deleted, ["p1"])
        XCTAssertEqual(model.list.items, [])
        XCTAssertNil(model.problem)
    }

    func testNotesThatNoLongerFitAreTheOldest() async throws {
        fake.set { [chats] server in
            server.routes = { r in
                if r.route == "/projects/p1/memory" {
                    return .json(#"{"items":[{"id":"1","text":"aaaa"},{"id":"2","text":"bbbb"}],"maxPromptChars":5,"maxNotes":2}"#)
                }
                return chats.handle(r)
            }
        }
        await signIn()
        let notes = ProjectNotesModel(engine.pages!, project: "p1")
        await notes.load()
        XCTAssertEqual(notes.omitted, ["1"])
        XCTAssertTrue(notes.full)
        let added = await notes.add("cccc")
        XCTAssertFalse(added)
    }
}
#endif
