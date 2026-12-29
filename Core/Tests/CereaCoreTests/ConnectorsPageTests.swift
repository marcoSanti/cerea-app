#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Connectors and computers of a `FakeCerea`.
final class FakeConnectors: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var signedIn = false
    var refuseSwitch = false

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }
    func finishSignIn() { locked { signedIn = true } }

    private func item(_ status: String) -> String {
        #"{"id":"connector:1","name":"Notes","kind":"personal","enabled":true,"status":"\#(status)","tools":[{"name":"search","description":null}],"detail":{"url":"https://notes.example/mcp","manageable":true,"canSignIn":true,"auth":{"type":"oauth","scopes":[]},"something":"new"}}"#
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        let line = "\(r.method) \(r.route) \(r.body)"
        if r.method != "GET" { locked { log.append(line) } }
        switch (r.method, r.route) {
        case ("GET", "/connectors"):
            let status = locked { signedIn } ? "ready" : "needs_sign_in"
            return .json(#"{"items":[\#(item(status)),{"id":"mine/notes","name":"laptop: notes","kind":"computer","enabled":false,"status":"ready","tools":[],"computer":{"id":"d1","server":"notes","position":0}}]}"#)
        case ("GET", "/computers"):
            return .json(#"{"items":[{"id":"d1","name":"laptop","online":true,"pending":false,"agents":{"used":false,"switchable":true},"connectors":{"servers":[],"browser":null}}]}"#)
        case ("PATCH", "/connectors"):
            if locked({ refuseSwitch }) { return .json(#"{"code":"conflict","detail":"Not now."}"#, status: 409) }
            return .json(item("ready"))
        case ("POST", "/connectors/sign-in"):
            return .json(#"{"authorizeUrl":"https://provider.example/authorize"}"#)
        case ("POST", "/connectors"):
            if r.body.contains("Taken") {
                return .json(#"{"code":"conflict","detail":"A connector named Taken exists.","fields":["body.name"]}"#, status: 409)
            }
            return .json(item("ready"), status: 201)
        default: return nil
        }
    }
}

@MainActor
final class ConnectorsPageTests: APITestCase {
    private var server = FakeConnectors()
    private var page: ConnectorsPageModel!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeConnectors()
        routes { [server] in server.handle($0) }
        page = ConnectorsPageModel(context(revision: 2, features: ["localConnectors": true]),
                                   pacing: TestPacing().pacing)
        await page.load()
    }

    private func context(revision: Int, features: [String: Bool]) -> PageContext {
        let context = PageContext(client: client, engine: nil)
        context.revision = revision
        context.features = features
        return context
    }

    func testComputersShowOnlyWhereTheServerOffersThem() async {
        for (revision, features) in [(1, ["localConnectors": true]), (2, [:])] {
            let page = ConnectorsPageModel(context(revision: revision, features: features))
            await page.load()
            XCTAssertTrue(page.computers.isEmpty)
            XCTAssertFalse(page.computersOffered)
            XCTAssertFalse(page.canAddComputer)
        }
        XCTAssertTrue(page.computersOffered)
    }

    func testTheBrowserExtensionNeedsBothSwitchesAndANewEnoughServer() {
        let both = ["localConnectors": true, "browser": true]
        XCTAssertTrue(ConnectorsPageModel(context(revision: 3, features: both)).browserExtensionOffered)
        XCTAssertFalse(ConnectorsPageModel(context(revision: 2, features: both)).browserExtensionOffered)
        XCTAssertFalse(ConnectorsPageModel(context(revision: 3, features: ["browser": true])).browserExtensionOffered)
        XCTAssertFalse(ConnectorsPageModel(context(revision: 3, features: ["localConnectors": true])).browserExtensionOffered)
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<2000 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(done())
    }

    func testGroupsAndSettingsAreRead() throws {
        XCTAssertEqual(page.own.map(\.id), ["connector:1"])
        XCTAssertTrue(page.provided.isEmpty)
        let computer = try XCTUnwrap(page.computers.first)
        XCTAssertEqual(page.connectors(on: computer).map(\.id), ["mine/notes"])
        XCTAssertEqual(page.own[0].detail?.url, "https://notes.example/mcp")
        XCTAssertEqual(page.own[0].detail?.auth?.type, "oauth")
    }

    func testARefusedSwitchGoesBack() async throws {
        server.refuseSwitch = true
        page.setEnabled("connector:1", false)
        XCTAssertEqual(page.connector("connector:1")?.enabled, false)
        await until { page.connector("connector:1")?.enabled == true }
        XCTAssertEqual(page.problems["connector:1"], .server("Not now."))
    }

    func testSignInWaitsUntilTheConnectorIsReady() async throws {
        var opened: [URL] = []
        page.signIn("connector:1") { [server] url in opened.append(url); server.finishSignIn() }
        XCTAssertTrue(page.signingIn.contains("connector:1"))
        await until { page.signingIn.isEmpty }
        XCTAssertEqual(opened.map(\.absoluteString), ["https://provider.example/authorize"])
        XCTAssertEqual(page.connector("connector:1")?.status, "ready")
        XCTAssertNil(page.problems["connector:1"])
    }

    func testANewConnectorWithAKeyAndARefusedName() async throws {
        var draft = ConnectorDraft()
        draft.name = "Taken"
        draft.url = "https://x.example/mcp"
        draft.kind = .key
        draft.key = "s3cret-value"
        XCTAssertFalse("\(draft)".contains("s3cret"))
        XCTAssertTrue(draft.complete(new: true))
        let form = ResourceForm(page.context, draft)
        let refused = await form.save { try await page.add($0) }
        XCTAssertFalse(refused)
        XCTAssertTrue(form.refused("name"))
        form.value.name = "Fine"
        let added = await form.save { try await page.add($0) }
        XCTAssertTrue(added)
        // What was typed as a secret is not held after it was sent.
        XCTAssertEqual(form.value.key, "")
        XCTAssertTrue(server.sent.last?.contains(#""key":"s3cret-value""#) == true)
    }

    func testAChangeSendsOnlyWhatChanged() throws {
        let before = ConnectorDraft(page.own[0])
        var after = before
        after.about = "My notes"
        XCTAssertEqual(after.change(from: before), ["description": .string("My notes")])
        after = before
        after.kind = .key
        after.key = "k"
        XCTAssertEqual(after.change(from: before), ["auth": .object(["type": .string("key"), "key": .string("k")])])
    }
}
#endif
