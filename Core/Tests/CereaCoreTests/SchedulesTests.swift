#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// The schedules of a `FakeCerea`.
final class FakeSchedules: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var refusals: [String: (String, Int)] = [:]
    private var on = true
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }
    func refuse(_ route: String, _ code: String, _ status: Int) { locked { refusals[route] = (code, status) } }

    static func schedule(_ id: String, enabled: Bool = true, kind: String = "chat", extra: String = "") -> String {
        let target = kind == "chat"
            ? #"{"kind":"chat","chat":{"mode":"new","model":"m","projectId":"p1","permissionMode":"allow"}}"#
            : #"{"kind":"agent","agent":{"computerId":"d1","workspaceId":"w1","sessionMode":"existing","agentId":"s1","permissionMode":"ask","names":{"computer":"box","workspace":"repo","agent":"Fix"}}}"#
        return #"{"id":"\#(id)","name":"Report","target":\#(target),"targetLabel":"Chat › News","prompt":"Go","recurrence":{"type":"weekly","weekly":{"day":5,"at":"16:00"}},"timezone":"Europe/Rome","enabled":\#(enabled),"nextRunAt":null,"firedCount":1,"maxOccurrences":3,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"\#(extra)}"#
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        if r.method != "GET" { locked { log.append("\(r.method) \(r.route) \(r.body)") } }
        if let (code, status) = locked({ refusals.removeValue(forKey: r.route) }) {
            return .json(#"{"code":"\#(code)","detail":"Refused."}"#, status: status)
        }
        switch (r.method, r.route) {
        case ("GET", "/schedules"):
            let list = [Self.schedule("a", enabled: locked { on }), Self.schedule("b", kind: "agent",
                        extra: #","lastStatus":"failed""#)]
            return .json(#"{"items":[\#(list.joined(separator: ","))],"maxSchedules":20}"#)
        case ("PATCH", "/schedules"):
            locked { on = !r.body.contains(#""enabled":false"#) }
            return .json(Self.schedule("a", enabled: locked { on }))
        case ("POST", "/schedules"): return .json(Self.schedule("c"), status: 201)
        case ("DELETE", "/schedules"): return .init(status: 204)
        case ("POST", "/schedules/run"):
            return .json(#"{"id":"r1","scheduleId":"a","firedAt":"2026-01-02T00:00:00Z","status":"skipped-still-running","trigger":"manual","detail":"Busy."}"#)
        case ("GET", "/computers"):
            return .json(#"{"items":[{"id":"d1","name":"box","online":true,"agents":{"used":true}}]}"#)
        case ("GET", "/agents/auto-approval"):
            return .json(#"{"settings":{"enabled":true,"threshold":0.8,"sessionStartStep":"auto","sessionStartModel":"m"},"frame":{"defaultInstructions":""}}"#)
        case ("GET", "/settings"): return .json(#"{"toolApprovalPolicy":"always-allow"}"#)
        case ("GET", "/schedules/access"): return .json(#"{"required":true,"granted":false,"active":false,"chatSchedules":1}"#)
        case ("POST", "/schedules/preview"): return .json(#"{"description":"x","next":["2026-01-02T15:00:00Z"]}"#)
        case ("GET", "/agents"):
            return .json(#"{"items":[{"id":"s1","workspaceId":"w1","engineId":"e","title":"Top","state":"idle"},{"id":"s2","workspaceId":"w1","engineId":"e","title":"Child","state":"idle","parentId":"s1"}]}"#)
        case ("POST", "/workspaces"): return .json(#"{"id":"w9","name":"new","path":"/x"}"#)
        default: return nil
        }
    }
}

@MainActor
final class SchedulesTests: APITestCase {
    private var server = FakeSchedules()
    private var context: PageContext!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeSchedules()
        routes { [server] in server.handle($0) }
        context = PageContext(client: client, engine: nil)
        context.features = ["schedules": true, "agentSchedules": true]
    }

    func testAPlannedExtraCheckIsReadAndAnOlderServerHasNone() throws {
        let decoder = JSONDecoder()
        let plain = try decoder.decode(Schedule.self, from: Data(FakeSchedules.schedule("a").utf8))
        XCTAssertNil(plain.again)
        let planned = try decoder.decode(Schedule.self, from: Data(FakeSchedules.schedule(
            "a", extra: #","again":{"at":"2026-01-03T09:00:00Z","note":"Look once more."}"#).utf8))
        XCTAssertEqual(planned.again, Schedule.Again(at: "2026-01-03T09:00:00Z", note: "Look once more."))
        // A shape that is not known fails nothing else.
        let odd = try decoder.decode(Schedule.self, from: Data(FakeSchedules.schedule("a", extra: #","again":true"#).utf8))
        XCTAssertNil(odd.again)
    }

    func testListFiltersSwitchesAndRuns() async {
        let model = SchedulesModel(context)
        await model.load()
        XCTAssertEqual(model.shown.map(\.id), ["a", "b"])
        XCTAssertEqual(model.maxSchedules, 20)
        XCTAssertEqual(model.access?.granted, false)
        XCTAssertEqual(model.schedules.map(\.needsAttention), [false, true])
        model.filter = .agent
        XCTAssertEqual(model.shown.map(\.id), ["b"])
        await model.setEnabled("a", false)
        XCTAssertEqual(model.schedule("a")?.enabled, false)
        await model.runNow("a")
        XCTAssertEqual(model.ran?.status.known, .skippedStillRunning)
        server.refuse("/schedules/run", "conflict", 409)
        await model.runNow("a")
        XCTAssertEqual(model.problem, .server("Refused."))
    }

    /// A view that goes away while it reads must not leave the sidebar's read superseded.
    func testAReadGoesOnWhenWhoeverAskedIsGone() async {
        let model = SchedulesModel(context)
        let first = Task { await model.load() }
        let second = Task { await model.load() }
        second.cancel()
        await first.value
        await second.value
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.schedules.map(\.id), ["a", "b"])
    }

    func testAScheduleGoneIsDroppedFromTheHistoryPage() async {
        let model = SchedulesModel(context)
        await model.load()
        model.showHistory("a")
        server.refuse("/schedules", "not_found", 404)
        await model.delete("a")
        XCTAssertNil(model.problem)
    }

    func testWhatIsMissingIsSaidInOrder() {
        var draft = ScheduleDraft(kind: .chat)
        XCTAssertEqual(draft.problem(grantMissing: false), .name)
        draft.name = "n"
        XCTAssertEqual(draft.problem(grantMissing: true), .grant)
        XCTAssertEqual(draft.problem(grantMissing: false), .chat)
        draft.chatMode = .new
        XCTAssertEqual(draft.problem(grantMissing: false), .model)
        draft.model = "m"
        XCTAssertEqual(draft.problem(grantMissing: false), .prompt)
        draft.prompt = "p"
        draft.stopAfter = "0"
        XCTAssertEqual(draft.problem(grantMissing: false), .stopAfter)
        draft.stopAfter = ""
        XCTAssertNil(draft.problem(grantMissing: false))
        draft.kind = .agent
        XCTAssertEqual(draft.problem(grantMissing: true), .computer)
    }

    func testScheduleFromAChatSendsTheChatAsItsPattern() throws {
        var draft = ScheduleDraft(chat: "c1", title: "News")
        draft.prompt = "p"
        var chat = try XCTUnwrap(draft.body["target"]?.object?["chat"]?.object)
        XCTAssertEqual(chat["mode"], .string("continue"))
        XCTAssertEqual(chat["conversationId"], .string("c1"))
        draft.chatMode = .dedicated
        chat = try XCTUnwrap(draft.body["target"]?.object?["chat"]?.object)
        XCTAssertEqual(chat["conversationId"], .string("c1"))
        XCTAssertNil(chat["model"])
    }

    func testAScheduleBeingEditedKeepsWhatItHolds() throws {
        let decode = { (text: String) in try decodeJSON(Schedule.self, from: Data(text.utf8)) }
        let chat = ScheduleDraft(try decode(FakeSchedules.schedule("a")))
        XCTAssertEqual(chat.repeats, .weekly)
        XCTAssertEqual(chat.weekday, 5)
        XCTAssertEqual(chat.at, "16:00")
        XCTAssertEqual(chat.stopAfter, "3")
        XCTAssertEqual(chat.chatPermission, .allow)
        XCTAssertEqual(chat.body["target"]?.object?["chat"]?.object?["projectId"], .string("p1"))

        let agent = ScheduleDraft(try decode(FakeSchedules.schedule("b", kind: "agent")))
        let sent = try XCTUnwrap(agent.body["target"]?.object?["agent"]?.object)
        XCTAssertEqual(sent["sessionMode"], .string("existing"))
        XCTAssertEqual(sent["agentId"], .string("s1"))
        XCTAssertEqual(sent["names"]?.object?["workspace"], .string("repo"))
    }

    func testANewWorkspaceIsMadeOnceEvenWhenTheScheduleIsRefused() async {
        let model = SchedulesModel(context)
        model.new(ScheduleDraft(kind: .agent))
        let editor = model.editor!
        editor.draft.name = "n"
        editor.draft.prompt = "p"
        editor.draft.computer = "d1"
        editor.draft.workspace = ScheduleDraft.newWorkspace
        editor.draft.newPath = "/x"
        server.refuse("/schedules", "invalid_request", 400)
        var saved = await editor.save()
        XCTAssertFalse(saved)
        XCTAssertEqual(editor.failure, .server("Refused."))
        XCTAssertEqual(editor.draft.workspace, "w9")
        saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(server.sent.filter { $0.hasPrefix("POST /workspaces") }.count, 1)
        XCTAssertFalse(server.sent.last!.contains("maxOccurrences"))
    }

    func testLeavingAFormAsksOnlyForWhatTheUserWrote() async {
        let model = SchedulesModel(PageContext(client: client, engine: nil))
        model.new()
        let editor = model.editor!
        await editor.load()
        XCTAssertFalse(editor.unsaved)
        editor.draft.prompt = "Sum up the week"
        XCTAssertTrue(editor.unsaved)
        editor.draft.prompt = ""
        XCTAssertFalse(editor.unsaved)
        // Any field counts, not only the words.
        editor.draft.enabled = false
        XCTAssertTrue(editor.unsaved)
    }

    func testTheUsersChoiceOfPermissionSurvivesTheFormComingBack() async {
        let model = SchedulesModel(context)
        model.new(ScheduleDraft(kind: .agent))
        let editor = model.editor!
        await editor.load()
        XCTAssertEqual(editor.draft.chatPermission, .allow)
        XCTAssertEqual(editor.draft.permission, .allow)
        XCTAssertEqual(editor.draft.computer, "d1")
        XCTAssertFalse(editor.unsaved, "what loading filled in")
        editor.draft.chatPermission = .ask
        editor.draft.permission = .deny
        editor.draft.agentModel = ""
        await editor.load()
        XCTAssertEqual(editor.draft.chatPermission, .ask)
        XCTAssertEqual(editor.draft.permission, .deny)
        await editor.loadComputers()
        XCTAssertEqual(editor.draft.permission, .deny)
    }

    func testAChoiceMadeBeforeTheSettingsAreThereIsKept() async {
        let model = SchedulesModel(context)
        model.new(ScheduleDraft(kind: .agent))
        let editor = model.editor!
        editor.draft.permission = .deny
        await editor.load()
        XCTAssertEqual(editor.draft.permission, .deny)
    }

    func testSubAgentsAreNotOfferedAsSessions() async {
        let model = SchedulesModel(context)
        model.new(ScheduleDraft(kind: .agent))
        let editor = model.editor!
        await editor.load()
        await editor.choose(workspace: "w1")
        XCTAssertEqual(editor.sessions.map(\.id), ["s1"])
    }

    func testThePreviewSaysWhenTheTimetableIsRefused() async {
        let model = SchedulesModel(context)
        model.new()
        let editor = model.editor!
        editor.pacing = TestPacing().pacing
        await editor.refreshPreview()
        XCTAssertEqual(editor.preview?.next.count, 1)
        server.refuse("/schedules/preview", "invalid_request", 400)
        await editor.refreshPreview()
        XCTAssertNil(editor.preview)
        XCTAssertEqual(editor.previewProblem, .server("Refused."))
    }
}
#endif

#if os(macOS) || os(Linux)
/// Saving while the server asks for a new sign-in.
@MainActor
final class ScheduleSignInTests: EngineTestCase {
    private var server = FakeSchedules()

    private func form() async -> (SchedulesModel, ScheduleEditorModel) {
        server = FakeSchedules()
        fake.set { [chats, server] in $0.routes = { server.handle($0) ?? chats.handle($0) } }
        await signIn()
        engine.pages!.features = ["schedules": true, "agentSchedules": true]
        let model = SchedulesModel(engine.pages!)
        model.new(ScheduleDraft(kind: .agent))
        let editor = model.editor!
        editor.draft.name = "n"
        editor.draft.prompt = "p"
        editor.draft.computer = "d1"
        editor.draft.workspace = "w1"
        server.refuse("/schedules", "reauth_required", 401)
        return (model, editor)
    }

    private var created: Int { server.sent.filter { $0.hasPrefix("POST /schedules ") }.count }

    /// The browser's answer to the sign-in that waits.
    private func consent() {
        guard let url = opened.last, let query = fake.consent(url, allow: true),
              let redirect = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
              let back = URL(string: redirect + "?" + query) else { return XCTFail("no sign-in to answer") }
        URLSession.shared.dataTask(with: back).resume()
    }

    func testTheFormClosesOnceTheScheduleIsMadeAfterTheSignIn() async {
        let (model, editor) = await form()
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(model.route, .list)
        XCTAssertNil(model.editor)
        // The one that was refused, and the one after the sign-in.
        XCTAssertEqual(created, 2)
    }

    func testNothingIsSentForAFormThatWasLeftDuringTheSignIn() async {
        let (model, editor) = await form()
        allow = nil
        let saving = Task { await editor.save() }
        await until { if case .signingIn = $0.phase { return true } else { return false } }
        while opened.count < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(editor.saving)
        model.showList()
        model.new()
        let next = model.editor
        consent()
        let saved = await saving.value
        XCTAssertFalse(saved)
        XCTAssertFalse(editor.saving)
        XCTAssertEqual(created, 1)
        XCTAssertTrue(model.editor === next)
    }

    func testTheListNeedsNoSignInAfterSigningInAgain() async {
        server = FakeSchedules()
        fake.set { [chats, server] in $0.routes = { server.handle($0) ?? chats.handle($0) } }
        await signIn()
        engine.pages!.features = ["schedules": true]
        let model = SchedulesModel(engine.pages!)
        server.refuse("/schedules", "reauth_required", 401)
        await model.load()
        XCTAssertTrue(model.needsSignIn)
        server.refuse("/schedules", "reauth_required", 401)
        await model.signInAgain()
        XCTAssertFalse(model.needsSignIn)
        XCTAssertEqual(model.phase, .loaded)
    }
}
#endif
