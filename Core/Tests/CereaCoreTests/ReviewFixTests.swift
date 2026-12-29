#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Sharing with a group, and the client secret of a connector.
@MainActor
final class SharingAndSecretTests: EngineTestCase {
    func testEveryPageOfGroupsIsReadAndAGroupIsNamedByItsId() async throws {
        let sent = Bodies()
        fake.set { [chats] server in
            server.routes = { r in
                switch (r.method, r.route) {
                case ("GET", "/projects/p1"):
                    return .json(#"{"id":"p1","name":"Grant","members":[],"permissions":{"change":true,"share":true}}"#)
                case ("GET", "/billing-accounts"):
                    return r.path.contains("cursor=2")
                        ? .json(#"{"items":[{"id":"lab-b","name":"The second lab"}]}"#)
                        : .json(#"{"items":[{"id":"lab-a","name":"The first lab"}],"nextCursor":"2"}"#)
                case ("POST", "/projects/p1/members"):
                    sent.add(r.body)
                    return .json(#"{"id":"p1","name":"Grant","members":[]}"#)
                default: return chats.handle(r)
                }
            }
        }
        await signIn()
        engine.pages!.revision = 2
        let model = ProjectModel(engine.pages!, id: "p1")
        await model.load()
        XCTAssertEqual(model.groups.map(\.id), ["lab-a", "lab-b"])
        _ = await model.share(kind: "group", model.groups[1].id)
        XCTAssertTrue(sent.all.first?.contains(#""principal":"lab-b""#) == true, "\(sent.all)")
    }

    func testANewAddressOrClientNeedsTheStoredSecretAgain() async throws {
        let stored = #"{"id":"c","name":"N","kind":"personal","enabled":true,"tools":[],"detail":{"url":"https://a.example/mcp","auth":{"type":"oauth","ownClient":true,"clientId":"me","clientSecretStored":true,"scopes":[]}}}"#
        let before = ConnectorDraft(try JSONDecoder().decode(ConnectorInfo.self, from: Data(stored.utf8)))
        var draft = before
        draft.about = "Mine"
        XCTAssertFalse(draft.secretNeeded(from: before))
        XCTAssertTrue(draft.complete(new: false, from: before))
        for change in [{ (d: inout ConnectorDraft) in d.url = "https://b.example/mcp" },
                       { (d: inout ConnectorDraft) in d.clientID = "other" }] {
            var draft = before
            change(&draft)
            XCTAssertTrue(draft.secretNeeded(from: before))
            XCTAssertFalse(draft.complete(new: false, from: before))
            draft.clientSecret = "again"
            XCTAssertFalse(draft.secretNeeded(from: before))
            XCTAssertTrue(draft.complete(new: false, from: before))
        }
        // A client that has none is sent without one, which drops the stored one.
        var none = before
        none.noSecret = true
        none.clientSecret = "typed before"
        XCTAssertFalse(none.secretNeeded(from: before))
        XCTAssertTrue(none.complete(new: false, from: before))
        XCTAssertEqual(none.change(from: before)["auth"],
                       .object(["type": .string("oauth_client"), "clientId": .string("me")]))
        // Another way to sign in replaces the client, so there is no secret to keep.
        var other = before
        other.url = "https://b.example/mcp"
        other.kind = .none
        XCTAssertTrue(other.complete(new: false, from: before))
    }
}

/// What a handler was sent.
final class Bodies: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []
    func add(_ body: String) { lock.lock(); defer { lock.unlock() }; bodies.append(body) }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return bodies }
    var count: Int { all.count }
}

/// What waits for a recent sign-in is told how it ended, once, and only for this sign-in.
@MainActor
final class RenewalFixTests: LiveFixCase {
    private var ran = 0

    /// A body the server first refuses for an old sign-in.
    private func body() -> @MainActor () async throws -> Void {
        let pages = engine.pages!
        return { [unowned self] in
            ran += 1
            guard ran == 1 else { return }
            fake.set { $0.reauthOnMe = true }
            defer { fake.set { $0.reauthOnMe = false } }
            _ = try await pages.client.me()
        }
    }

    private func start() async -> Task<PageContext.Outcome, Never> {
        await signIn()
        allow = nil
        let pages = engine.pages!, work = body()
        let waiting = Task { await pages.attemptSignedIn(work) }
        await until { if case .signingIn = $0.phase { return true } else { return false } }
        return waiting
    }

    private func expectGivenUp(_ give: () -> Void) async {
        let waiting = await start()
        give()
        let outcome = await waiting.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(engine.afterRenewal)
        XCTAssertEqual(ran, 1)
    }

    func testCancellingTheSignInIsSaidToWhoWaits() async { await expectGivenUp { engine.cancelSignIn() } }
    func testChangingTheServerGivesUpWhatWaited() async { await expectGivenUp { engine.changeServer() } }
    func testSigningOutGivesUpWhatWaited() async { await expectGivenUp { engine.signOut() } }
    func testCancellingTheAddressScreenGivesUpWhatWaited() async { await expectGivenUp { engine.cancelSetup() } }

    func testWhatWaitedRunsAfterTheRenewal() async {
        await signIn()
        let outcome = await engine.pages!.attemptSignedIn(body())
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(ran, 2)
    }

    func testNothingRunsForAnAccountThatIsGone() async {
        await signIn()
        let pages = engine.pages!
        engine.signOut()
        var sent = false
        let answer = await pages.attempt { sent = true }
        XCTAssertNil(answer)
        XCTAssertFalse(sent)
        let outcome = await pages.attemptSignedIn { sent = true }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(sent)
    }
}

/// Where this device is, sent only while the user says so.
@MainActor
final class LocationFixTests: LiveFixCase {
    func testAKeptPositionGoesWithThePermission() async {
        var recent = RecentPlace()
        let place = DeviceLocation(latitude: 1, longitude: 2, accuracy: 3), then = Date()
        recent.keep(place, at: then)
        XCTAssertEqual(recent.place(allowed: true, now: then + 60), place)
        XCTAssertNil(recent.place(allowed: true, now: then + 301))
        XCTAssertNil(recent.place(allowed: false, now: then + 60))
        XCTAssertNil(recent.place(allowed: true, now: then + 60), "dropped, not only withheld")
    }

    func testAChoiceStillOnItsWayDecides() async {
        var forgotten = 0
        configure = { env in
            env.deviceLocation = { DeviceLocation(latitude: 45, longitude: 7, accuracy: 100) }
            env.forgetLocation = { forgotten += 1 }
        }
        make()
        let gate = DispatchSemaphore(value: 0)
        fake.set { [chats] f in
            f.routes = { r in
                if r.route == "/settings" {
                    if r.method == "GET" { return .json(#"{"locationMode":"device"}"#) }
                    gate.wait()
                    return .init(status: 204)
                }
                return chats.handle(r)
            }
        }
        await signIn()
        await openA()
        let store = engine.pages!.userSettings
        await store.load()
        store.change(.location(mode: "off", place: nil))
        engine.send("hello")
        await eventually { self.chats.posts.count == 1 }
        XCTAssertFalse("\(chats.posts[0])".contains("location"))
        XCTAssertGreaterThan(forgotten, 0)
        gate.signal()
        await eventually { !store.saving }
    }
}

/// A computer's connector, turned on where the server wants a recent sign-in first.
@MainActor
final class ConnectorSwitchFixTests: LiveFixCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        private var asks = true
        private var gate: DispatchSemaphore?
        private var arrived: (@Sendable () -> Void)?
        func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
        var isOn: Bool { locked { on } }
        func holdList(_ told: @escaping @Sendable () -> Void) -> DispatchSemaphore {
            let made = DispatchSemaphore(value: 0)
            locked { gate = made; arrived = told }
            return made
        }
        func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
            switch (r.method, r.route) {
            case ("GET", "/connectors"):
                let (now, gate, told) = locked { () -> (Bool, DispatchSemaphore?, (@Sendable () -> Void)?) in
                    let out = (on, self.gate, arrived)
                    self.gate = nil; arrived = nil
                    return out
                }
                told?()
                gate?.wait()
                return .json(#"{"items":[{"id":"mine/notes","name":"notes","kind":"computer","enabled":\#(now),"status":"ready","tools":[],"computer":{"id":"d1","server":"notes","position":0}}]}"#)
            case ("GET", "/computers"): return .json(#"{"items":[]}"#)
            case ("PATCH", "/connectors"):
                let refuse = locked { () -> Bool in
                    defer { asks = false }
                    return asks
                }
                if refuse {
                    var reply = FakeCerea.Reply.json(#"{"code":"reauth_required","status":401}"#, status: 401)
                    reply.headers.append("WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\"")
                    return reply
                }
                locked { on = true }
                return .json(#"{"id":"mine/notes","name":"notes","kind":"computer","enabled":true,"tools":[]}"#)
            default: return nil
            }
        }
    }

    private let server = Server()

    private func page() async -> ConnectorsPageModel {
        fake.set { [chats, server] f in f.routes = { server.handle($0) ?? chats.handle($0) } }
        await signIn()
        let page = ConnectorsPageModel(engine.pages!, pacing: pacing.pacing)
        await page.load()
        return page
    }

    func testTheSwitchStaysOnThroughTheSignIn() async {
        let page = await page()
        page.setEnabled("mine/notes", true)
        await eventually { self.server.isOn }
        for _ in 0..<200 { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(page.connector("mine/notes")?.enabled, true)
        XCTAssertNil(page.problems["mine/notes"])
    }

    func testACancelledSignInTurnsTheSwitchBack() async {
        let page = await page()
        allow = nil
        page.setEnabled("mine/notes", true)
        await until { if case .signingIn = $0.phase { return true } else { return false } }
        XCTAssertEqual(page.connector("mine/notes")?.enabled, true)
        engine.cancelSignIn()
        await eventually { page.connector("mine/notes")?.enabled == false }
        XCTAssertFalse(server.isOn)
    }

    func testAListOnItsWayDoesNotTurnOffWhatWasTurnedOn() async {
        let page = await page()
        var gate: DispatchSemaphore!
        var loading: Task<Void, Never>!
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            gate = server.holdList { arrived.resume() }
            loading = Task { await page.load() }
        }
        // The list was read while it was off.
        page.setEnabled("mine/notes", true)
        await eventually { self.server.isOn }
        for _ in 0..<200 { try? await Task.sleep(nanoseconds: 2_000_000) }
        gate.signal()
        await loading.value
        XCTAssertEqual(page.connector("mine/notes")?.enabled, true)
    }
}
#endif
