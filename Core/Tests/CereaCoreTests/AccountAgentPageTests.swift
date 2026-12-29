#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Usage, shared links and the agent settings of a `FakeCerea`.
final class FakeAccountPages: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }

    static let approval = #"{"settings":{"enabled":false,"decisionModelId":null,"threshold":0.85,"instructions":"","perClass":{"command":"you"},"sessionStartStep":"ask","sessionStartModel":null},"sessionModels":[],"frame":{"defaultInstructions":"Routine work only.","top":"a","bottom":"b","exampleWithContext":{"command":"ls","input":"x"}},"deploymentEnabled":true,"killSwitchOn":false,"decisionModels":["judge"],"catalogue":"ok"}"#

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        if r.method != "GET" { locked { log.append("\(r.method) \(r.route) \(r.body)") } }
        switch (r.method, r.route) {
        case ("GET", "/shares"):
            return .json(#"{"items":[{"id":"l1","title":"Plan","audience":"anyone","status":"active","views":3}],"enabled":true,"onAppOrigin":true}"#)
        case ("DELETE", "/shares/l1"): return .init(status: 204)
        case ("GET", "/agents/auto-approval"): return .json(Self.approval)
        case ("PATCH", "/agents/auto-approval"): return .json(Self.approval)
        case ("GET", "/agents/connectors"):
            return .json(#"{"options":[{"key":"c1","name":"Notes","kind":"connector","summary":""}],"computers":[],"selected":[],"appsToo":false}"#)
        case ("PATCH", "/agents/connectors"): return .json(#"{"code":"forbidden","detail":"Not now."}"#, status: 403)
        case ("GET", "/agents/review-log"):
            let entry = #"{"id":"ID","time":"2026-01-01T00:00:00Z","computerId":"d1","computerName":"laptop","agentId":"a","class":"command","summary":"ls","probability":0.9,"outcome":"allowed","reason":"","applied":true,"modelId":"judge"}"#
            return r.path.contains("cursor=")
                ? .json(#"{"items":[\#(entry.replacingOccurrences(of: "ID", with: "r2"))]}"#)
                : .json(#"{"items":[\#(entry.replacingOccurrences(of: "ID", with: "r1"))],"nextCursor":"n"}"#)
        default: return nil
        }
    }
}

@MainActor
final class AccountAgentPageTests: APITestCase {
    private var server = FakeAccountPages()
    private var context: PageContext!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeAccountPages()
        routes { [server] in server.handle($0) }
        context = PageContext(client: client, engine: nil)
    }

    func testARevokedLinkStaysListedAsRevoked() async {
        let page = SharedLinksPageModel(context)
        await page.load()
        await page.revoke("l1")
        XCTAssertEqual(page.links.map(\.status), ["revoked"])
    }

    func testTheDefaultPolicyIsNotStoredAsTheUsersOwn() async throws {
        let page = AgentSettingsPageModel(context)
        await page.load()
        let form = try XCTUnwrap(page.form)
        XCTAssertEqual(form.value.instructions, "Routine work only.")
        XCTAssertEqual(form.value.perClass["command"], "you")
        XCTAssertEqual(form.value.perClass["outside"], "rules")
        form.value.enabled = true
        XCTAssertFalse(form.value.valid, "a reviewer needs a model")
        form.value.modelID = "judge"
        await page.save()
        let body = try XCTUnwrap(server.sent.first { $0.hasPrefix("PATCH /agents/auto-approval") })
        XCTAssertFalse(body.contains("instructions"), body)
        form.value.instructions = "Never <<< that"
        XCTAssertEqual(form.value.marker, "<<<")
    }

    func testSavingApprovalSendsOnlyWhatChanged() async throws {
        let page = AgentSettingsPageModel(context)
        await page.load()
        let form = try XCTUnwrap(page.form)
        form.value.threshold = AutoApprovalDraft.threshold(typed: " 0,9 ")
        form.value.perClass["web"] = "you"
        await page.save()
        let body = try XCTUnwrap(server.sent.first { $0.hasPrefix("PATCH /agents/auto-approval") })
        let json = String(body.dropFirst("PATCH /agents/auto-approval ".count))
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(sent.keys.sorted(), ["perClass", "threshold"])
        XCTAssertEqual(sent["perClass"] as? [String: String], ["web": "you"])
        XCTAssertEqual(AutoApprovalDraft.threshold(typed: "high"), 0)
    }

    func testAnEditKeepsWhatChangedElsewhere() {
        var old = AutoApprovalDraft(), new = AutoApprovalDraft()
        new.enabled = true
        new.perClass["web"] = "you"
        var typed = old
        typed.threshold = 0.9
        typed.follow(new, from: old)
        XCTAssertEqual(typed.threshold, 0.9)
        XCTAssertTrue(typed.enabled)
        XCTAssertEqual(typed.perClass["web"], "you")
    }

    func testAFailedOlderPageKeepsTheLog() async {
        let page = AgentSettingsPageModel(context)
        await page.readLog()
        routes { _ in .json(#"{"code":"internal","detail":"Later."}"#, status: 500) }
        await page.readLog(more: true)
        XCTAssertEqual(page.logPhase, .loaded)
        XCTAssertEqual(page.log.map(\.id), ["r1"])
        XCTAssertNotNil(page.logMoreProblem)
        routes { [server] in server.handle($0) }
        await page.readLog(more: true)
        XCTAssertEqual(page.log.map(\.id), ["r1", "r2"])
        XCTAssertNil(page.logMoreProblem)
    }

    func testARefusedConnectorChoiceGoesBack() async {
        let page = AgentSettingsPageModel(context)
        await page.load()
        await page.setAllowed("c1", true)
        XCTAssertFalse(page.allows("c1"))
        XCTAssertEqual(page.connectorProblem, .server("Not now."))
    }

    func testOlderEntriesOfTheLogAreAdded() async {
        let page = AgentSettingsPageModel(context)
        await page.readLog()
        await page.readLog(more: true)
        XCTAssertEqual(page.log.map(\.id), ["r1", "r2"])
        XCTAssertNil(page.logCursor)
        XCTAssertEqual(page.logComputers, ["d1": "laptop"])
    }
}
#endif
