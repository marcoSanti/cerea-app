#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Memory and skills of a `FakeCerea`.
final class FakeMemorySkills: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }

    private func memory(_ id: String, _ text: String) -> String {
        #"{"id":"\#(id)","text":"\#(text)","source":"user","inPrompt":true,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#
    }
    static let mine = #"{"id":"s1","name":"notes","description":"Take notes","scope":"user","enabled":true,"updatedAt":"2026-01-01T00:00:00Z","files":["scripts/a.py"]}"#
    static let theirs = #"{"id":"s2","name":"charts","description":"Draw","scope":"deployment","enabled":true,"updatedAt":"2026-01-01T00:00:00Z","files":[]}"#

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        if r.method != "GET" { locked { log.append("\(r.method) \(r.route) \(r.body)") } }
        switch (r.method, r.route) {
        case ("GET", "/memories"): return .json(#"{"items":[\#(memory("m1", "Likes tea"))]}"#)
        case ("POST", "/memories"): return .json(memory("m1", "Likes tea"), status: 201)
        case ("DELETE", "/memories/m1"): return .json(#"{"code":"not_found","detail":""}"#, status: 404)
        case ("GET", "/skills"): return .json(#"{"items":[\#(Self.mine),\#(Self.theirs)]}"#)
        case ("PATCH", "/skills/s1"): return .json(#"{"code":"forbidden","detail":"Not now."}"#, status: 403)
        case ("POST", "/skills"):
            return .json(#"{"code":"conflict","detail":"You already have a skill named notes.","fields":["body.content"]}"#, status: 409)
        case ("POST", "/skills/import"):
            return .json(Self.mine.replacingOccurrences(of: #""s1","name":"notes""#, with: #""s3","name":"apples""#), status: 201)
        default: return nil
        }
    }
}

@MainActor
final class MemorySkillsPageTests: APITestCase {
    private var server = FakeMemorySkills()
    private var context: PageContext!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeMemorySkills()
        routes { [server] in server.handle($0) }
        context = PageContext(client: client, engine: nil)
    }

    func testAMemoryAlreadyThereIsNotListedTwiceAndOneGoneIsDropped() async {
        let page = MemoryPageModel(context)
        await page.load()
        page.draft = " Likes tea "
        await page.add()
        XCTAssertEqual(page.memories.map(\.id), ["m1"])
        XCTAssertEqual(page.draft, "")
        await page.delete("m1")
        XCTAssertEqual(page.memories, [])
        XCTAssertNil(page.problem)
    }

    func testARefusedSwitchGoesBackAndANameTakenIsSaid() async {
        let page = SkillsPageModel(context)
        await page.load()
        XCTAssertEqual(page.own.map(\.id), ["s1"])
        XCTAssertEqual(page.provided.map(\.id), ["s2"])
        await page.setEnabled("s1", false)
        XCTAssertEqual(page.skills[0].enabled, true)
        XCTAssertEqual(page.problem, .server("Not now."))

        let form = ResourceForm(context, SkillsPageModel.template)
        let saved = await form.save { try await page.save($0, id: nil) }
        XCTAssertFalse(saved)
        XCTAssertTrue(form.refused("content"))
    }

    func testAnImportedSkillTakesItsPlaceByName() async throws {
        let page = SkillsPageModel(context)
        await page.load()
        let zip = URL(fileURLWithPath: dir).appendingPathComponent("apples.zip")
        try Data("PK".utf8).write(to: zip)
        await page.importZip(zip)
        XCTAssertEqual(page.skills.map(\.id), ["s3", "s1", "s2"])
        XCTAssertTrue(server.sent.contains { $0.contains(#"filename="apples.zip""#) })
    }
}
#endif
