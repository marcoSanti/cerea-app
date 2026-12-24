#if os(macOS) || os(Linux)
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// Signing in and staying signed in, against `FakeCerea` over real connections.
final class SignInSessionTests: XCTestCase {
    private var dir = ""
    private var clock = TestClock()
    private var fake: FakeCerea!
    private var store: TokenStore { TokenStore(directory: dir + "/sign-in") }
    private var file: String { dir + "/sign-in/tokens.json" }
    private let redirect = "org.cerea.app:/callback"
    private var watchdog: Watchdog?

    override func setUpWithError() throws {
        watchdog = Watchdog(name)
        dir = NSTemporaryDirectory() + "cereasignin-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        clock = TestClock()
        fake = try FakeCerea(clock: clock)
    }

    override func tearDown() {
        watchdog?.stop()
        fake.stop()
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func session(_ server: URL? = nil, store: TokenStore? = nil) throws -> SignInSession {
        let clock = clock
        return try SignInSession(server: server ?? fake.address, store: store ?? self.store, now: { clock.now },
                                 sleep: { clock.sleep($0) })
    }

    private func answer(_ attempt: SignInAttempt, allow: Bool = true) throws -> SignInReturn {
        try XCTUnwrap(SignInReturn(query: XCTUnwrap(fake.consent(attempt.url, allow: allow))))
    }

    private func signIn(_ s: SignInSession, replacing: Bool = false) async throws {
        let attempt = try await s.start(appName: "Cerea for Mac", deviceName: "Laptop", redirectURI: redirect)
        try await s.finish(attempt, answer(attempt), replacingAccount: replacing)
    }

    private func signedIn() async throws -> SignInSession {
        let s = try session()
        try await signIn(s)
        return s
    }

    private func entry() throws -> SignInEntry? { try store.entry(fake.address.absoluteString) }

    private func failure<T>(_ body: () async throws -> T) async -> Error? {
        do { _ = try await body(); return nil } catch { return error }
    }

    private func expect<T>(_ want: SignInError, _ body: () async throws -> T, line: UInt = #line) async {
        let error = await failure(body)
        XCTAssertEqual(error as? SignInError, want, "\(String(describing: error))", line: line)
    }

    // MARK: Signing in

    func testSignInThenMeWithNoCookie() async throws {
        let s = try await signedIn()
        let me = try await s.me()
        XCTAssertEqual(me.user?.email, "ada@example.org")
        XCTAssertEqual(me.client?.appName, "Cerea for Mac")
        XCTAssertEqual(me.limits?.maxAttachmentBytes, 10)
        XCTAssertNil(me.limits?.messagesPerMinute)
        XCTAssertTrue(me.isOn("projects"))
        XCTAssertFalse(me.isOn("chat"))
        XCTAssertFalse(me.isOn("unheard-of"))
        let account = try await s.signedInAccount()
        XCTAssertEqual(account?.username, "ada")
        // Discovery and the token endpoint set a cookie: none came back.
        XCTAssertTrue(fake.requests.allSatisfy { $0.headers["cookie"] == nil })
        XCTAssertEqual(fake.requests("/discovery").count, 1)
    }

    func testMeToleratesWhatItDoesNotKnow() async throws {
        let s = try await signedIn()
        fake.set { $0.meExtra = #"{"user":null,"features":{"a":true,"b":"yes"}}"# }
        let me = try await s.me()
        XCTAssertNil(me.user)
        XCTAssertEqual(me.features, ["a": true])
    }

    func testDeniedIsCancelledAndNothingIsExchanged() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let denied = try answer(attempt, allow: false)
        await expect(.cancelled) { try await s.finish(attempt, denied) }
        XCTAssertEqual(fake.grants("authorization_code"), 0)
        XCTAssertNil(try entry())
    }

    func testWrongStateAndWrongIssuerAreNotExchanged() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        var values = try answer(attempt).values
        values["state"] = "forged"
        let forged = try XCTUnwrap(SignInReturn(query: FormEncoding.encode(values.map { ($0.key, $0.value) })))
        await expect(.wrongState) { try await s.finish(attempt, forged) }
        values["state"] = attempt.state
        values["iss"] = "https://other.example"
        let mixed = try XCTUnwrap(SignInReturn(query: FormEncoding.encode(values.map { ($0.key, $0.value) })))
        await expect(.wrongIssuer) { try await s.finish(attempt, mixed) }
        XCTAssertEqual(fake.grants("authorization_code"), 0)
    }

    func testFinishingAnAttemptTwiceSendsNothingAndKeepsTheSignIn() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try answer(attempt)
        try await s.finish(attempt, back)
        await expect(.codeRefused) { try await s.finish(attempt, back) }
        XCTAssertEqual(fake.grants("authorization_code"), 1)
        XCTAssertEqual(fake.liveSignIns, 1)
        clock.advance(900)
        _ = try await s.accessToken()
        _ = try await s.me()
    }

    func testNoPublicAPIAndSignInNotOffered() async throws {
        fake.set { $0.discoveryOverride = (404, "<html>") }
        let s = try session()
        await expect(.noPublicAPI) { try await s.discovery() }
        fake.set { $0.discoveryOverride = (200, #"{"apiBasePath":"/a","issuer":"i","signIn":{"available":false}}"#) }
        await expect(.signInUnavailable) { try await s.discovery() }
        fake.set { $0.discoveryOverride = (503, "") }
        await expect(.unavailable(retryAfter: nil)) { try await s.discovery() }
        XCTAssertThrowsError(try SignInSession.shared(server: URL(string: "http://c.example")!, store: store))
    }

    func testRedirectsAreRefused() async throws {
        let other = try FakeCerea(clock: clock)
        defer { other.stop() }
        let elsewhere = other.address.absoluteString + "/api/v3/"

        fake.set { $0.redirectTo = ["/discovery": elsewhere + "discovery"] }
        let s = try session()
        await expect(.serverRedirected) { try await s.discovery() }

        fake.set { $0.redirectTo = ["/auth/token": elsewhere + "auth/token"] }
        await expect(.serverRedirected) { try await self.signIn(s) }

        fake.set { $0.redirectTo = [:] }
        try await signIn(s)
        fake.set { $0.redirectTo = ["/me": elsewhere + "me"] }
        await expect(.serverRedirected) { try await s.me() }

        clock.advance(900)
        fake.set { $0.redirectTo = ["/auth/token": elsewhere + "auth/token"] }
        await expect(.serverRedirected) { try await s.accessToken() }

        fake.set { $0.redirectTo = ["/auth/revoke": elsewhere + "auth/revoke"] }
        let out = try await s.signOut()
        XCTAssertEqual(out, .removedHereOnly)
        XCTAssertEqual(other.requests.count, 0, "nothing was sent to the other server")
    }

    func testTheTokenIsSentToTheServerOnly() async throws {
        let s = try await signedIn()
        for address in ["https://evil.example/api/v3/me", "http://127.0.0.1:1/chat/api/v3/me"] {
            await expect(.unsafeAddress) { try await s.send(URLRequest(url: URL(string: address)!)) }
        }
    }

    // MARK: Refreshing

    func testRefreshesShortlyBeforeExpiry() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(839)
        let same = try await s.accessToken()
        XCTAssertEqual(same, first)
        clock.advance(2)
        let second = try await s.accessToken()
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(try entry()?.accessToken, second, "saved before it was handed out")
        XCTAssertEqual(fake.grants("refresh_token"), 1)
    }

    /// Holds the token endpoint, starts `count` callers and returns once all wait for one refresh
    /// and its request has reached the server.
    private func crowd(_ s: SignInSession, _ count: Int) async -> (gate: DispatchSemaphore, tasks: [Task<String, Error>]) {
        let gate = DispatchSemaphore(value: 0)
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        fake.set { $0.hold = gate; $0.held = { arrived.yield(()) } }
        let (stream, told) = AsyncStream<Int>.makeStream()
        await s.watchWaiting { told.yield($0) }
        let tasks = (0..<count).map { _ in Task { try await s.accessToken() } }
        for await waiting in stream where waiting == count { break }
        for await _ in arrivals { break }
        return (gate, tasks)
    }

    func testManyCallersShareOneRefresh() async throws {
        let s = try await signedIn()
        clock.advance(900)
        let (gate, tasks) = await crowd(s, 20)
        gate.signal()
        var tokens = Set<String>()
        for task in tasks { tokens.insert(try await task.value) }
        XCTAssertEqual(tokens.count, 1)
        XCTAssertEqual(fake.grants("refresh_token"), 1)
        XCTAssertEqual(try entry()?.accessToken, tokens.first)
    }

    func testACancelledCallerLosesNothing() async throws {
        let s = try await signedIn()
        clock.advance(900)
        let (gate, tasks) = await crowd(s, 3)
        tasks[0].cancel()
        gate.signal()
        let cancelled = await tasks[0].result
        XCTAssertThrowsError(try cancelled.get()) { XCTAssertTrue($0 is CancellationError) }
        let one = try await tasks[1].value, two = try await tasks[2].value
        XCTAssertEqual(one, two)
        XCTAssertEqual(try entry()?.accessToken, one)
        XCTAssertEqual(fake.grants("refresh_token"), 1)
    }

    func testALostAnswerIsAskedForAgain() async throws {
        let s = try await signedIn()
        let id = try XCTUnwrap(entry()?.signInID)
        clock.advance(900)
        fake.set { $0.lostAnswers = 1 }
        let token = try await s.accessToken()
        XCTAssertEqual(fake.grants("refresh_token"), 2)
        XCTAssertEqual(try entry()?.accessToken, token)
        XCTAssertTrue(fake.isLive(id))
        _ = try await s.me()
    }

    func testThreeLostAnswersKeepTheTokens() async throws {
        let s = try await signedIn()
        let before = try entry()
        clock.advance(900)
        fake.set { $0.lostAnswers = 3 }
        await expect(.unavailable(retryAfter: nil)) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 3)
        XCTAssertEqual(try entry(), before)
        // Still within the server's window, and the pair it made is unused.
        _ = try await s.accessToken()
        XCTAssertNotEqual(try entry()?.refreshToken, before?.refreshToken)
    }

    func testAProxysLostAnswerIsAskedForAgain() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(502, nil)] }
        _ = try await s.accessToken()
        XCTAssertEqual(fake.grants("refresh_token"), 2)
    }

    func testNoRepeatOnceTheServersWindowHasPassed() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.lostAnswers = 1 }
        let (gate, tasks) = await crowd(s, 1)
        clock.advance(26)
        gate.signal()
        let result = await tasks[0].result
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? SignInError, .unavailable(retryAfter: nil)) }
        XCTAssertEqual(fake.grants("refresh_token"), 1)
    }

    // MARK: A failure after the server may have rotated

    func testA503AfterRotatingIsAskedForAgainAfterRetryAfter() async throws {
        let s = try await signedIn()
        let id = try XCTUnwrap(entry()?.signInID)
        clock.advance(900)
        fake.set { $0.failuresAfterActing = 1 }
        let token = try await s.accessToken()
        XCTAssertEqual(clock.slept, [5])
        XCTAssertEqual(fake.grants("refresh_token"), 2)
        XCTAssertEqual(Set(fake.requests("/auth/token").suffix(2).map(\.body)).count, 1, "the same token")
        XCTAssertEqual(try entry()?.accessToken, token)
        XCTAssertTrue(fake.isLive(id))
        _ = try await s.me()
    }

    func testARetryAfterThatDoesNotFitIsNotWaitedFor() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.failuresAfterActing = 1; $0.failureRetryAfter = 60 }
        _ = try await s.accessToken()
        XCTAssertEqual(clock.slept, [5], "the usual pause instead")
        XCTAssertEqual(fake.grants("refresh_token"), 2)
    }

    func testAServerThatKeepsFailingIsAskedThreeTimes() async throws {
        let s = try await signedIn()
        let before = try entry()
        clock.advance(900)
        fake.set { $0.failuresAfterActing = 9 }
        await expect(.unavailable(retryAfter: 5)) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 3)
        XCTAssertEqual(clock.slept, [5, 5])
        XCTAssertEqual(try entry(), before)
        await expect(.unavailable(retryAfter: 5)) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 3, "not before Retry-After")

        // 15 s after the first send: 12 more would pass the window, which did not start anew. 5 fit.
        clock.advance(5)
        fake.set { $0.failuresAfterActing = 1; $0.failureRetryAfter = 12 }
        _ = try await s.accessToken()
        XCTAssertEqual(clock.slept, [5, 5, 5])
        XCTAssertEqual(fake.grants("refresh_token"), 5)
    }

    func testARotatedTokenAfterTheWindowEndsTheSignIn() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.failuresAfterActing = 3 }
        await expect(.unavailable(retryAfter: 5)) { try await s.accessToken() }
        clock.advance(30)
        await expect(.signInRequired) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 4)
        XCTAssertEqual(fake.liveSignIns, 0)
    }

    func testATokenThatWasNotRotatedStillWorksAfterTheWindow() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(503, 5), (503, 5), (503, 5)] }
        await expect(.unavailable(retryAfter: 5)) { try await s.accessToken() }
        clock.advance(30)
        _ = try await s.accessToken()
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testAGoodTokenIsNotHeldUpByTheRepeats() async throws {
        let clock = clock
        let (sleeping, asleep) = AsyncStream<Void>.makeStream()
        let (wake, woken) = AsyncStream<Void>.makeStream()
        let s = try SignInSession(server: fake.address, store: store, now: { clock.now }, sleep: {
            asleep.yield(())
            for await _ in wake { break }
            clock.sleep($0)
        })
        try await signIn(s)
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.failuresAfterActing = 1 }
        // Returns while the repeat still waits: the one who started it, and one who came later.
        let starter = try await s.accessToken()
        for await _ in sleeping { break }
        let later = try await s.accessToken()
        XCTAssertEqual([starter, later], [first, first])
        XCTAssertEqual(fake.grants("refresh_token"), 1, "one refresh at a time")
        // Held up after all: the rest would wait for a refresh that is over.
        if starter != first || later != first { return }

        // A refused token waits for that one refresh.
        fake.expireAccessTokens()
        let (waiting, told) = AsyncStream<Int>.makeStream()
        await s.watchWaiting { told.yield($0) }
        let refused = Task { try await s.me() }
        // Once with the old token, and again after its 401.
        var seen = 0
        for await _ in waiting { seen += 1; if seen == 2 { break } }
        woken.yield(())
        _ = try await refused.value
        XCTAssertEqual(fake.grants("refresh_token"), 2)
        XCTAssertNotEqual(try entry()?.accessToken, first)
    }

    func testAnEarlyRefreshThatIsNeverAnsweredStillHandsOutTheGoodToken() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.lostAnswers = 3 }
        let same = try await s.accessToken()
        XCTAssertEqual(same, first)
        await s.settle()
        XCTAssertEqual(fake.grants("refresh_token"), 3)
    }

    func testARateLimitedEarlyRefreshStillHandsOutTheGoodToken() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.tokenFailures = [(429, 60)] }
        let same = try await s.accessToken()
        XCTAssertEqual(same, first)
        XCTAssertEqual(fake.grants("refresh_token"), 1, "a 429 is not repeated")
    }

    func testSendsArePacedWhenTheServerSaysNoTime() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.lostAnswers = 3 }
        await expect(.unavailable(retryAfter: nil)) { try await s.accessToken() }
        XCTAssertEqual(clock.slept, [5, 5], "no answer")
        clock.advance(30)
        fake.set { $0.tokenFailures = [(502, nil), (504, nil)] }
        _ = try? await s.accessToken()
        XCTAssertEqual(clock.slept, [5, 5, 5, 5], "502 and 504")

        let other = try await signedIn()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(503, nil)] }
        _ = try await other.accessToken()
        XCTAssertEqual(clock.slept, [5, 5, 5, 5, 5], "503 without Retry-After")
    }

    func testAPauseThatDoesNotFitIsSkipped() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.lostAnswers = 1 }
        let (gate, tasks) = await crowd(s, 1)
        clock.advance(22)
        fake.set { $0.hold = nil }
        gate.signal()
        _ = try await tasks[0].value
        XCTAssertEqual(clock.slept, [])
        XCTAssertEqual(fake.grants("refresh_token"), 2)
    }

    func testA429AfterADoubtfulSendDoesNotWaitPastTheWindow() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(503, nil), (429, 60)] }
        await expect(.unavailable(retryAfter: 20)) { try await s.accessToken() }
        clock.advance(20)
        _ = try await s.accessToken()
        XCTAssertEqual(fake.grants("refresh_token"), 3)
    }

    func testA429InDoubtDoesNotGiveTheOldToken() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.tokenFailures = [(503, nil), (503, nil), (503, nil)] }
        _ = try await s.accessToken()
        await s.settle()
        fake.set { $0.tokenFailures = [(429, 60)] }
        await expect(.unavailable(retryAfter: 15)) { try await s.accessToken() }
        // Until then the token is handed out as before, unexpired.
        let meanwhile = try await s.accessToken()
        XCTAssertEqual(meanwhile, first)
    }

    func testADoubtAboutAReplacedTokenDoesNotCount() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(503, nil), (503, nil), (503, nil)] }
        _ = try? await s.accessToken()
        try await signIn(s)
        let new = try entry()?.accessToken
        clock.advance(850)
        fake.set { $0.tokenFailures = [(429, 60)] }
        let token = try await s.accessToken()
        XCTAssertEqual(token, new)
    }

    func testARefusedTokenIsNotHandedBackByARateLimitedRefresh() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        fake.expireAccessTokens()
        let me = hold("/me")
        let asking = Task { try await s.me() }
        await me.arrived()
        clock.advance(850)
        fake.set { $0.tokenFailures = [(429, 60)] }
        let refresh = hold("/auth/token")
        let (waiting, told) = AsyncStream<Int>.makeStream()
        await s.watchWaiting { told.yield($0) }
        let early = Task { try await s.accessToken() }
        await refresh.arrived()
        me.gate.signal()
        for await count in waiting where count == 2 { break }
        refresh.gate.signal()
        let kept = try await early.value
        XCTAssertEqual(kept, first)
        await expect(.unavailable(retryAfter: 60)) { try await asking.value }
    }

    func testAClockSetBackDoesNotKeepRefreshingBlocked() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(429, 60)] }
        await expect(.unavailable(retryAfter: 60)) { try await s.accessToken() }
        clock.advance(-10)
        let token = try await s.accessToken()
        XCTAssertNotEqual(token, first)
    }

    func testAGoodTokenWaitsForARefreshAfterADoubtfulOne() async throws {
        let s = try await signedIn()
        clock.advance(900)
        fake.set { $0.lostAnswers = 1 }
        let second = try await s.accessToken()
        clock.advance(850)
        let third = try await s.accessToken()
        XCTAssertNotEqual(third, second)
    }

    func testATokenThatExpiredWhileWaitingForDoubtIsNotHandedOut() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(890)
        fake.set { $0.lostAnswers = 1 }
        let (gate, tasks) = await crowd(s, 1)
        clock.advance(15)
        fake.set { $0.hold = nil }
        gate.signal()
        let token = try await tasks[0].value
        XCTAssertNotEqual(token, first)
    }

    /// Signs out while the refresh is held, and lets its answer go, lost.
    private func signOutDuringADoubtfulRefresh(_ s: SignInSession) async throws {
        clock.advance(900)
        fake.set { $0.lostAnswers = 3 }
        let (gate, tasks) = await crowd(s, 1)
        let (stream, told) = AsyncStream<Void>.makeStream()
        await s.watchExclusive { told.yield(()) }
        let out = Task { try await s.signOut() }
        for await _ in stream { break }
        fake.set { $0.hold = nil }
        gate.signal()
        let result = try await out.value
        XCTAssertEqual(result, .revoked, "the old token ends the rotated sign-in")
        _ = await tasks[0].result
    }

    func testASignOutStopsTheRepeats() async throws {
        let s = try await signedIn()
        try await signOutDuringADoubtfulRefresh(s)
        XCTAssertEqual(fake.grants("refresh_token"), 1)
        XCTAssertEqual(clock.slept, [])
        XCTAssertEqual(fake.liveSignIns, 0)
        XCTAssertNil(try entry())
    }

    func testASignOutDuringAPauseStopsTheRepeats() async throws {
        let clock = clock
        let (sleeping, asleep) = AsyncStream<Void>.makeStream()
        let (wake, woken) = AsyncStream<Void>.makeStream()
        let s = try SignInSession(server: fake.address, store: store, now: { clock.now }, sleep: {
            asleep.yield(())
            for await _ in wake { break }
            clock.sleep($0)
        })
        try await signIn(s)
        clock.advance(900)
        fake.set { $0.lostAnswers = 3 }
        let asking = Task { try await s.accessToken() }
        for await _ in sleeping { break }
        let (stream, told) = AsyncStream<Void>.makeStream()
        await s.watchExclusive { told.yield(()) }
        let out = Task { try await s.signOut() }
        for await _ in stream { break }
        woken.finish()
        let result = try await out.value
        XCTAssertEqual(result, .revoked)
        _ = await asking.result
        XCTAssertEqual(fake.grants("refresh_token"), 1)
        XCTAssertEqual(fake.liveSignIns, 0)
    }

    func testACodeExchangeThatFailsIsNotRepeated() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try answer(attempt)
        fake.set { $0.failuresAfterActing = 1 }
        await expect(.unavailable(retryAfter: 5)) { try await s.finish(attempt, back) }
        await expect(.codeRefused) { try await s.finish(attempt, back) }
        XCTAssertEqual(fake.grants("authorization_code"), 1)
        XCTAssertEqual(clock.slept, [])
    }

    func testAnAttemptOfAnotherServerIsNotFinishedHere() async throws {
        let other = try FakeCerea(clock: clock)
        defer { other.stop() }
        let theirs = try await session(other.address).start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try XCTUnwrap(SignInReturn(query: XCTUnwrap(other.consent(theirs.url))))
        let s = try session()
        _ = try await s.discovery()
        await expect(.unsafeAddress) { try await s.finish(theirs, back) }
        XCTAssertNil(try entry())
    }

    func testInvalidGrantMeansSignInAgain() async throws {
        let s = try await signedIn()
        fake.endAll()
        clock.advance(900)
        await expect(.signInRequired) { try await s.accessToken() }
        await expect(.signInRequired) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 1)
        let account = try await s.signedInAccount()
        XCTAssertNil(account)
        try await signIn(s)
        _ = try await s.accessToken()
    }

    func testUnavailableKeepsTheTokensAndWaitsAsAsked() async throws {
        let s = try await signedIn()
        let before = try entry()
        clock.advance(900)
        fake.set { $0.tokenFailures = [(503, 30), (503, 30), (503, 30)] }
        // In doubt, so no further than 25 s after the first send, 10 s ago.
        await expect(.unavailable(retryAfter: 15)) { try await s.accessToken() }
        XCTAssertEqual(try entry(), before)
        clock.advance(10)
        await expect(.unavailable(retryAfter: 5)) { try await s.accessToken() }
        XCTAssertEqual(fake.grants("refresh_token"), 3, "not asked again before Retry-After")
        clock.advance(20)
        fake.set { $0.tokenFailures = [(429, 60)] }
        await expect(.unavailable(retryAfter: 60)) { try await s.accessToken() }
        clock.advance(60)
        _ = try await s.accessToken()
        XCTAssertEqual(fake.grants("refresh_token"), 5)
        XCTAssertEqual(clock.slept, [5, 5], "30 s never fits, and a 429 is not repeated")
    }

    func testAnEarlyRefreshThatFailsStillHandsOutTheGoodToken() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.tokenFailures = [(503, nil), (503, nil), (503, nil)] }
        let same = try await s.accessToken()
        XCTAssertEqual(same, first)
        await s.settle()
    }

    func testAGoodTokenIsHandedOutWhileTheServerAsksToWait() async throws {
        let s = try await signedIn()
        let first = try await s.accessToken()
        clock.advance(850)
        fake.set { $0.tokenFailures = [(503, 30), (503, 30), (503, 30)] }
        let atOnce = try await s.accessToken()
        await s.settle()
        let meanwhile = try await s.accessToken()
        XCTAssertEqual([atOnce, meanwhile], [first, first])
        XCTAssertEqual(fake.grants("refresh_token"), 3, "not asked again before Retry-After")
    }

    func testNetworkErrorKeepsTheTokens() async throws {
        let s = try await signedIn()
        let before = try entry()
        clock.advance(900)
        fake.stop()
        await expect(.unavailable(retryAfter: nil)) { try await s.accessToken() }
        XCTAssertEqual(try entry(), before)
    }

    func testA401RefreshesAndRepeatsOnce() async throws {
        let s = try await signedIn()
        fake.expireAccessTokens()
        _ = try await s.me()
        XCTAssertEqual(fake.requests("/me").count, 3, "sign-in's, the refused one and the repeat")
        XCTAssertEqual(fake.grants("refresh_token"), 1)

        fake.set { $0.refuseAccess = true }
        await expect(.badResponse(status: 401)) { try await s.me() }
        XCTAssertEqual(fake.requests("/me").count, 5)
        XCTAssertEqual(fake.grants("refresh_token"), 2)
    }

    // MARK: Reauthentication and accounts

    func testReauthRequiredRenewsTheSameSignIn() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        fake.set { $0.reauthOnMe = true }
        let need = Reauthentication(maxAge: 600, signInID: before.signInID)
        await expect(.reauthRequired(need)) { try await s.me() }
        XCTAssertEqual(fake.grants("refresh_token"), 0)

        fake.set { $0.reauthOnMe = false }
        let attempt = try await s.start(appName: "Another name", deviceName: "x", redirectURI: redirect, renewing: need)
        let query = try XCTUnwrap(FormEncoding.decode(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)!.percentEncodedQuery!))
        XCTAssertEqual(query["max_age"], "600")
        XCTAssertEqual(query["sign_in_id"], before.signInID)
        XCTAssertEqual(query["client_id"], "Cerea for Mac", "the server renews only under the same name")
        try await s.finish(attempt, answer(attempt))
        XCTAssertEqual(try entry()?.signInID, before.signInID)
        XCTAssertNotEqual(try entry()?.accessToken, before.accessToken)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testAnotherAccountDoesNotReplaceTheOneKept() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        fake.set { $0.user = SignInAccount(username: "bob", name: "Bob", email: "bob@example.org") }
        await expect(.differentAccount) { try await self.signIn(s) }
        XCTAssertEqual(try entry(), before)
        XCTAssertEqual(fake.liveSignIns, 1, "the new sign-in was revoked")
        XCTAssertTrue(fake.isLive(before.signInID))

        try await signIn(s, replacing: true)
        XCTAssertEqual(try entry()?.account?.username, "bob")
        XCTAssertFalse(fake.isLive(before.signInID), "the replaced sign-in was revoked")
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testARenewalThatComesBackAsAnotherSignInIsRefused() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        // A server that ignores `sign_in_id` and makes a new one.
        let need = Reauthentication(maxAge: nil, signInID: before.signInID)
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect, renewing: need)
        var parts = try XCTUnwrap(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "&sign_in_id=\(before.signInID)", with: "")
        let back = try XCTUnwrap(SignInReturn(query: XCTUnwrap(fake.consent(XCTUnwrap(parts.url)))))
        await expect(.differentAccount) { try await s.finish(attempt, back) }
        XCTAssertEqual(try entry(), before)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    // MARK: Signing out

    func testSignOutRevokesAndRemoves() async throws {
        let s = try await signedIn()
        let out = try await s.signOut()
        XCTAssertEqual(out, .revoked)
        XCTAssertNil(try entry())
        XCTAssertEqual(fake.liveSignIns, 0)
        let again = try await s.signOut()
        XCTAssertEqual(again, .notSignedIn)
        await expect(.notSignedIn) { try await s.accessToken() }
    }

    func testSignOutWhenTheServerCannotBeReached() async throws {
        let s = try await signedIn()
        fake.set { $0.revokeStatus = 503 }
        let out = try await s.signOut()
        XCTAssertEqual(out, .removedHereOnly)
        XCTAssertNil(try entry())
    }

    func testSignOutRepeatsARevokeThatFailed() async throws {
        let s = try await signedIn()
        fake.set { $0.revokeFailures = 2 }
        let out = try await s.signOut()
        XCTAssertEqual(out, .revoked)
        XCTAssertEqual(clock.slept, [5, 5])
        XCTAssertEqual(fake.liveSignIns, 0)
    }

    func testSignOutGivesUpOnARevokeThatKeepsFailing() async throws {
        let s = try await signedIn()
        fake.set { $0.revokeFailures = 9 }
        let out = try await s.signOut()
        XCTAssertEqual(out, .removedHereOnly)
        XCTAssertEqual(fake.requests("/auth/revoke").count, 3)
        XCTAssertNil(try entry())
    }

    func testSignOutWaitsForTheRefreshAndRevokesTheNewToken() async throws {
        let s = try await signedIn()
        clock.advance(900)
        let (gate, tasks) = await crowd(s, 1)
        let (stream, told) = AsyncStream<Void>.makeStream()
        await s.watchExclusive { told.yield(()) }
        let out = Task { try await s.signOut() }
        for await _ in stream { break }
        XCTAssertEqual(fake.requests("/auth/revoke").count, 0, "not while the refresh is under way")
        fake.set { $0.hold = nil }
        gate.signal()
        _ = try await tasks[0].value
        let result = try await out.value
        XCTAssertEqual(result, .revoked)
        XCTAssertNil(try entry())
        XCTAssertEqual(fake.liveSignIns, 0)
    }

    // MARK: Server mix-up

    func testAHostileServerNamingAnHonestOnesIssuerGetsNothing() async throws {
        let hostile = try FakeCerea(clock: clock)
        defer { hostile.stop() }
        let honest = fake.issuer
        hostile.set {
            $0.discoveryOverride = (200, """
            {"apiBasePath":"/chat/api/v3","issuer":"\(honest)","signIn":{"available":true,\
            "authorize":"/chat/app-sign-in","token":"/chat/api/v3/auth/token","revoke":"/chat/api/v3/auth/revoke"}}
            """)
        }
        let s = try session(hostile.address)
        do {
            let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
            // The hostile server's page sends the browser on to the honest one.
            let onward = attempt.url.absoluteString.replacingOccurrences(of: hostile.address.absoluteString, with: honest)
            let back = try XCTUnwrap(SignInReturn(query: XCTUnwrap(fake.consent(XCTUnwrap(URL(string: onward))))))
            try await s.finish(attempt, back)
            XCTFail("signed in")
        } catch {
            XCTAssertEqual(error as? SignInError, .issuerMismatch)
        }
        XCTAssertEqual(hostile.requests.map(\.path), ["/chat/api/v3/discovery"], "no code, no verifier")
    }

    // MARK: One session, one address

    func testOneSessionForAServerAndStore() throws {
        let other = TokenStore(directory: dir + "/other")
        let address = try XCTUnwrap(URL(string: "https://c.example/chat"))
        let spelled = try XCTUnwrap(URL(string: "https://C.Example:443/chat/"))
        var first: SignInSession? = try SignInSession.shared(server: address, store: store)
        XCTAssertTrue(try SignInSession.shared(server: spelled, store: store) === first)
        XCTAssertTrue(try SignInSession.shared(typed: " c.example/chat ", store: store) === first)
        XCTAssertFalse(try SignInSession.shared(server: address, store: other) === first)
        XCTAssertFalse(try SignInSession.shared(server: XCTUnwrap(URL(string: "https://c.example")), store: store) === first)
        struct WeakBox { weak var value: SignInSession? }
        let kept = WeakBox(value: first)
        first = nil
        XCTAssertNotNil(kept.value, "kept while the process runs")
    }

    func testTheSessionIsTheSameOnceASymlinkedStoreExists() throws {
        try FileManager.default.createDirectory(atPath: dir + "/real", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/real")
        let linked = TokenStore(directory: dir + "/link/sign-in")
        let first = try SignInSession.shared(server: fake.address, store: linked)
        try FileManager.default.createDirectory(atPath: dir + "/real/sign-in", withIntermediateDirectories: true)
        XCTAssertTrue(try SignInSession.shared(server: fake.address, store: linked) === first)
    }

    // MARK: A session nobody holds

    // Each test's store is in its own directory, so no test is given another's session.
    private func shared(_ store: TokenStore? = nil) throws -> SignInSession {
        try SignInSession.shared(server: fake.address, store: store ?? self.store)
    }

    /// Starts an attempt and lets go of the session.
    private func startAndDrop() async throws -> (SignInAttempt, SignInReturn) {
        let attempt = try await shared().start(appName: "a", deviceName: "d", redirectURI: redirect)
        return (attempt, try answer(attempt))
    }

    func testAnAttemptIsFinishedThoughNobodyHeldTheSession() async throws {
        let (attempt, back) = try await startAndDrop()
        try await shared().finish(attempt, back)
        XCTAssertNotNil(try entry())
    }

    func testACodeSentIsRememberedThoughNobodyHeldTheSession() async throws {
        let (attempt, back) = try await startAndDrop()
        try await shared().finish(attempt, back)
        // A new session would have discovery again, and send the code.
        _ = try await shared().discovery()
        await expect(.codeRefused) { try await self.shared().finish(attempt, back) }
        XCTAssertEqual(fake.grants("authorization_code"), 1)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    /// Signs in, then renews with saving broken, and lets go of the session.
    private func failToSaveARenewalAndDrop() async throws -> SignInEntry {
        let store = store
        let s = try shared(store)
        try await signIn(s)
        let before = try XCTUnwrap(entry())
        let (attempt, back) = try await openRenewal(s)
        let repair = try breakSaving(store)
        await expectStorageError { try await s.finish(attempt, back) }
        try repair()
        return before
    }

    func testAPairNotSavedIsStillThereThoughNobodyHeldTheSession() async throws {
        let before = try await failToSaveARenewalAndDrop()
        let token = try await shared().accessToken()
        XCTAssertNotEqual(token, before.accessToken)
        XCTAssertEqual(try entry()?.accessToken, token)
    }

    func testTheHostIsKeptInLowerCase() async throws {
        let s = try SignInSession(server: XCTUnwrap(URL(string: "https://C.Example:443/Chat/")), store: store, now: { Date() })
        XCTAssertEqual(s.server.absoluteString, "https://c.example/Chat")
        try store.set(sample("1"), for: "https://c.example/Chat")
        let signedIn = try await s.isSignedIn()
        XCTAssertTrue(signedIn)
    }

    // MARK: A connection that cannot be silenced

    func testAConnectionThatCouldNotBeSilencedIsClosedUnanswered() throws {
        let listener = try LoopbackReturn(timeout: 30, requestTimeout: 5, prepare: { _ in false })
        defer { listener.cancel() }
        listener.expect(state: "right")
        XCTAssertEqual(get(listener.redirectURI, "/callback?state=right&code=c"), "")
    }

    func testTheListenerTakesTheCookiesOfAllOfLoopback() async throws {
        let listener = try LoopbackReturn()
        listener.expect(state: "right")
        let cookie = String(repeating: "c", count: 60_000)
        let page = talk(listener.redirectURI, "GET /callback?state=right&code=c HTTP/1.1\r\nHost: x\r\nCookie: a=\(cookie)\r\n\r\n")
        XCTAssertTrue(page.hasPrefix("HTTP/1.1 200"), String(page.prefix(40)))
        listener.cancel()
    }

    // MARK: Renewing when what is held has changed

    /// A renewal of the sign-in held, allowed in the browser and not yet finished.
    private func openRenewal(_ s: SignInSession) async throws -> (SignInAttempt, SignInReturn) {
        let need = Reauthentication(maxAge: 600, signInID: try XCTUnwrap(entry()?.signInID))
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect, renewing: need)
        return (attempt, try answer(attempt))
    }

    func testAnOldRenewalDoesNotReplaceAnotherAccount() async throws {
        let s = try await signedIn()
        let (attempt, back) = try await openRenewal(s)
        // The server is not told, so the old sign-in can still be renewed there.
        fake.set { $0.user = SignInAccount(username: "bob"); $0.revokeStatus = 503 }
        try await signIn(s, replacing: true)
        let bob = try XCTUnwrap(entry())
        await expect(.differentAccount) { try await s.finish(attempt, back) }
        XCTAssertEqual(try entry(), bob)
    }

    func testASignOutWinsOverAnOldBrowserWindow() async throws {
        let s = try await signedIn()
        let (attempt, back) = try await openRenewal(s)
        fake.set { $0.revokeStatus = 503 }
        _ = try await s.signOut()
        fake.set { $0.revokeStatus = nil }
        await expect(.notSignedIn) { try await s.finish(attempt, back) }
        XCTAssertNil(try entry())
        XCTAssertEqual(fake.liveSignIns, 0, "the new pair was revoked")
    }

    func testARenewalWithNothingHeldIsNotStarted() async throws {
        let s = try await signedIn()
        let need = Reauthentication(maxAge: 600, signInID: try XCTUnwrap(entry()?.signInID))
        _ = try await s.signOut()
        await expect(.notSignedIn) {
            try await s.start(appName: "a", deviceName: "d", redirectURI: self.redirect, renewing: need)
        }
    }

    func testARenewalOfAReplacedSignInOnlyAsksForARecentOne() async throws {
        let s = try await signedIn()
        let need = Reauthentication(maxAge: 600, signInID: try XCTUnwrap(entry()?.signInID))
        try await signIn(s, replacing: true)
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect, renewing: need)
        let query = try XCTUnwrap(FormEncoding.decode(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)!.percentEncodedQuery!))
        XCTAssertNil(query["sign_in_id"])
        XCTAssertEqual(query["max_age"], "600")
        try await s.finish(attempt, answer(attempt))
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testARenewalOfASignInTheServerEndedStartsOver() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        // Ended on the server, which the app has not learnt.
        fake.endAll()
        let (attempt, back) = try await openRenewal(s)
        await expect(.renewalNotPossible) { try await s.finish(attempt, back) }
        XCTAssertEqual(fake.grants("authorization_code"), 1, "only the first sign-in's")
        XCTAssertEqual(try entry(), before)

        try await signIn(s)
        XCTAssertNotEqual(try entry()?.signInID, before.signInID)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testARenewalAsAnotherUserStartsOverAndComparesAccounts() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        fake.set { $0.user = SignInAccount(username: "bob") }
        let (attempt, back) = try await openRenewal(s)
        await expect(.renewalNotPossible) { try await s.finish(attempt, back) }
        await expect(.differentAccount) { try await self.signIn(s) }
        XCTAssertEqual(try entry(), before)
    }

    func testARenewalOfASignInKnownToHaveEndedLeavesItsIdOut() async throws {
        let s = try await signedIn()
        let need = Reauthentication(maxAge: 600, signInID: try XCTUnwrap(entry()?.signInID))
        fake.endAll()
        clock.advance(900)
        await expect(.signInRequired) { try await s.accessToken() }
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect, renewing: need)
        let query = try XCTUnwrap(FormEncoding.decode(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)!.percentEncodedQuery!))
        XCTAssertNil(query["sign_in_id"])
        XCTAssertEqual(query["max_age"], "600")
        try await s.finish(attempt, answer(attempt))
        XCTAssertNotEqual(try entry()?.signInID, need.signInID)
        XCTAssertEqual(try entry()?.ended, false)
    }

    // MARK: Saving fails

    /// From the next write on, something that cannot be renamed over is where the token file was.
    /// Returns what puts the file back.
    private func breakSaving(_ store: TokenStore) throws -> () throws -> Void {
        let file = file
        let kept = try Data(contentsOf: URL(fileURLWithPath: file))
        store.writing = {
            try? FileManager.default.removeItem(atPath: file)
            try? FileManager.default.createDirectory(atPath: file + "/blocked", withIntermediateDirectories: true)
        }
        return {
            store.writing = nil
            try FileManager.default.removeItem(atPath: file)
            try kept.write(to: URL(fileURLWithPath: file))
        }
    }

    private func expectStorageError<T>(_ body: () async throws -> T, line: UInt = #line) async {
        let error = await failure(body)
        guard case .storage = error as? SignInError else { return XCTFail("\(String(describing: error))", line: line) }
    }

    func testASignInThatCannotBeSavedIsRevokedAndTheOldOneKept() async throws {
        let store = store
        let s = try session(store: store)
        try await signIn(s)
        let before = try XCTUnwrap(entry())
        let repair = try breakSaving(store)
        await expectStorageError { try await self.signIn(s, replacing: true) }
        try repair()
        let token = try await s.accessToken()
        XCTAssertEqual(token, before.accessToken)
        XCTAssertEqual(try entry(), before)
        XCTAssertEqual(fake.liveSignIns, 1)
        XCTAssertTrue(fake.isLive(before.signInID))
    }

    func testARenewalThatCannotBeSavedIsKeptInMemory() async throws {
        let store = store
        let s = try session(store: store)
        try await signIn(s)
        let before = try XCTUnwrap(entry())
        let (attempt, back) = try await openRenewal(s)
        let repair = try breakSaving(store)
        await expectStorageError { try await s.finish(attempt, back) }
        try repair()
        let token = try await s.accessToken()
        XCTAssertNotEqual(token, before.accessToken)
        XCTAssertEqual(try entry()?.accessToken, token)
        XCTAssertEqual(try entry()?.signInID, before.signInID)
        XCTAssertTrue(fake.isLive(before.signInID))
    }

    func testAFailedSignInKeepsAPairThatWasStillToBeSaved() async throws {
        let store = store
        let s = try session(store: store)
        try await signIn(s)
        clock.advance(900)
        var repair = try breakSaving(store)
        await expectStorageError { try await s.accessToken() }
        try repair()
        repair = try breakSaving(store)
        await expectStorageError { try await self.signIn(s, replacing: true) }
        try repair()
        let token = try await s.accessToken()
        XCTAssertEqual(try entry()?.accessToken, token)
        XCTAssertEqual(fake.grants("refresh_token"), 1, "the refreshed pair was still there")
    }

    // MARK: Who the account is

    func testAKeptAccountThatWasNeverLearntHasItsOwnError() async throws {
        fake.set { $0.meStatus = 503 }
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        XCTAssertNil(before.account)
        fake.set { $0.meStatus = nil }
        await expect(.unknownKeptAccount) { try await self.signIn(s) }
        XCTAssertEqual(try entry(), before)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    /// `me` answers while a refresh is under way; `ending` makes that refresh fail for good.
    private func accountStoredDuringARefresh(ending: Bool) async throws {
        fake.set { $0.meStatus = 503 }
        let s = try await signedIn()
        fake.set { $0.meStatus = nil }
        let me = hold("/me")
        let asking = Task { try await s.me() }
        await me.arrived()
        clock.advance(900)
        if ending { fake.endAll() }
        let token = hold("/auth/token")
        let refreshing = Task { try await s.accessToken() }
        await token.arrived()
        me.gate.signal()
        _ = try await asking.value
        XCTAssertEqual(try entry()?.account?.username, "ada")
        token.gate.signal()
        let result = await refreshing.result
        XCTAssertEqual((try? result.get()) == nil, ending)
        XCTAssertEqual(try entry()?.ended, ending)
        XCTAssertEqual(try entry()?.account?.username, "ada")
    }

    func testARefreshKeepsAnAccountStoredMeanwhile() async throws { try await accountStoredDuringARefresh(ending: false) }
    func testAnEndedSignInKeepsAnAccountStoredMeanwhile() async throws { try await accountStoredDuringARefresh(ending: true) }

    func testTheUsersIdDecidesWhenBothSidesHaveIt() async throws {
        fake.set { $0.user = SignInAccount(id: "u1", username: "ada") }
        let s = try await signedIn()
        XCTAssertEqual(try entry()?.account?.id, "u1")
        fake.set { $0.user = SignInAccount(id: "u2", username: "ada") }
        await expect(.differentAccount) { try await self.signIn(s) }
        fake.set { $0.user = SignInAccount(id: "u1", username: "countess") }
        try await signIn(s)
        XCTAssertEqual(try entry()?.account?.username, "countess")
        // A server that does not give it: as before.
        fake.set { $0.user = SignInAccount(username: "countess"); $0.omitsUserID = true }
        try await signIn(s)
    }

    // MARK: Order and cancellation

    /// The next request whose path ends in `path` waits, its answer made, until the gate is signalled.
    private func hold(_ path: String) -> (gate: DispatchSemaphore, arrived: () async -> Void) {
        let gate = DispatchSemaphore(value: 0)
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        fake.set { $0.holdPath = path; $0.hold = gate; $0.held = { arrived.yield(()) } }
        return (gate, {
            for await _ in arrivals { break }
            self.fake.set { $0.hold = nil }
        })
    }

    /// Asks for the token while `path` is held, and checks that the caller waits.
    private func askWhileHeld(_ s: SignInSession, _ path: String,
                              _ body: @escaping @Sendable () async throws -> Void) async throws -> Result<String, Error> {
        let held = hold(path)
        let under = Task { try await body() }
        await held.arrived()
        let (events, event) = AsyncStream<String>.makeStream()
        await s.watchBlocked { event.yield("waits") }
        let asking = Task {
            defer { event.yield("answered") }
            return try await s.accessToken()
        }
        var first = ""
        for await value in events { first = value; break }
        XCTAssertEqual(first, "waits", path)
        held.gate.signal()
        try await under.value
        return await asking.result
    }

    func testTheTokenWaitsForASignOutAndAFinishUnderWay() async throws {
        let s = try await signedIn()
        let old = try XCTUnwrap(entry()?.accessToken)
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try answer(attempt)
        let new = try await askWhileHeld(s, "/auth/token") { try await s.finish(attempt, back) }.get()
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(new, try entry()?.accessToken)
        let gone = try await askWhileHeld(s, "/auth/revoke") { _ = try await s.signOut() }
        XCTAssertThrowsError(try gone.get()) { XCTAssertEqual($0 as? SignInError, .notSignedIn) }
    }

    /// Sends `me` while the server is in the state `refusal` sets, and replaces the sign-in before
    /// the refusal arrives.
    private func replacedBeforeTheRefusal(_ s: SignInSession, _ refusal: (FakeCerea) -> Void) async throws
        -> Result<(Data, HTTPURLResponse), Error> {
        let api = try await s.discovery().apiBase
        fake.set(refusal)
        let held = hold("/me")
        let asking = Task { try await s.send(URLRequest(url: api.appendingPathComponent("me"))) }
        await held.arrived()
        fake.set { $0.refuseAccess = false; $0.reauthOnMe = false }
        try await signIn(s, replacing: true)
        held.gate.signal()
        return await asking.result
    }

    func testA401IsNotRepeatedAsTheSignInThatReplacedThisOne() async throws {
        let s = try await signedIn()
        let result = try await replacedBeforeTheRefusal(s) { $0.refuseAccess = true }
        XCTAssertEqual(try result.get().1.statusCode, 401)
        XCTAssertEqual(fake.requests("/me").count, 3, "two sign-ins' and the refused one")
    }

    func testReauthRequiredNamesTheSignInThatAsked() async throws {
        let s = try await signedIn()
        let old = try XCTUnwrap(entry()?.signInID)
        let result = try await replacedBeforeTheRefusal(s) { $0.reauthOnMe = true }
        XCTAssertNotEqual(try entry()?.signInID, old)
        XCTAssertThrowsError(try result.get()) {
            XCTAssertEqual($0 as? SignInError, .reauthRequired(Reauthentication(maxAge: 600, signInID: old)))
        }
    }

    func testA401AfterAnotherCallerRefreshedDoesNotRefreshAgain() async throws {
        let s = try await signedIn()
        fake.expireAccessTokens()
        let held = hold("/me")
        let slow = Task { try await s.me() }
        await held.arrived()
        _ = try await s.me()
        held.gate.signal()
        _ = try await slow.value
        XCTAssertEqual(fake.grants("refresh_token"), 1)
    }

    func testACodeIsNotPostedAgainAfterALostAnswer() async throws {
        fake.set { $0.lostAnswers = 1 }
        let s = try session()
        await expect(.unavailable(retryAfter: nil)) { try await self.signIn(s) }
        XCTAssertEqual(fake.grants("authorization_code"), 1)
        XCTAssertNil(try entry())
    }

    func testANewSignInOverAKeptOneNeedsMe() async throws {
        let s = try await signedIn()
        let before = try XCTUnwrap(entry())
        fake.set { $0.meStatus = 503 }
        await expect(.unavailable(retryAfter: nil)) { try await self.signIn(s) }
        XCTAssertEqual(try entry(), before)
        XCTAssertEqual(fake.liveSignIns, 1)
    }

    func testSignOutRemovesAlsoWhenDiscoveryFails() async throws {
        _ = try await signedIn()
        fake.set { $0.discoveryOverride = (503, "") }
        let out = try await session().signOut()
        XCTAssertEqual(out, .removedHereOnly)
        XCTAssertNil(try entry())
    }

    func testARefreshKeepsTheAccount() async throws {
        let s = try await signedIn()
        clock.advance(900)
        _ = try await s.accessToken()
        XCTAssertEqual(try entry()?.account?.username, "ada")
    }

    func testMeSavesTheAccount() async throws {
        fake.set { $0.meStatus = 503 }
        let s = try await signedIn()
        fake.set { $0.meStatus = nil }
        _ = try await s.me()
        XCTAssertEqual(try entry()?.account?.username, "ada")
    }

    func testARenewalCarriesTheAccount() async throws {
        let s = try await signedIn()
        let (attempt, back) = try await openRenewal(s)
        fake.set { $0.meStatus = 503 }
        try await s.finish(attempt, back)
        XCTAssertEqual(try entry()?.account?.username, "ada")
    }

    func testACancelledFinishStillSaves() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try answer(attempt)
        let held = hold("/auth/token")
        let finishing = Task { try await s.finish(attempt, back) }
        await held.arrived()
        finishing.cancel()
        held.gate.signal()
        try await finishing.value
        XCTAssertNotNil(try entry())
    }

    func testACancelledSignOutStillRevokes() async throws {
        let s = try await signedIn()
        let held = hold("/auth/revoke")
        let leaving = Task { try await s.signOut() }
        await held.arrived()
        leaving.cancel()
        held.gate.signal()
        let out = try await leaving.value
        XCTAssertEqual(out, .revoked)
        XCTAssertNil(try entry())
    }

    func testExpiryCountsFromTheRequest() async throws {
        let s = try session()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: redirect)
        let back = try answer(attempt)
        for step in ["sign-in", "refresh"] {
            let sent = clock.now
            let held = hold("/auth/token")
            let working = Task {
                if step == "sign-in" { try await s.finish(attempt, back) } else { _ = try await s.accessToken() }
            }
            await held.arrived()
            clock.advance(100)
            held.gate.signal()
            try await working.value
            XCTAssertEqual(try entry()?.expiresAt, sent.addingTimeInterval(900), step)
            clock.advance(900)
        }
    }

    // MARK: Timeouts

    func testSignInsOwnRequestsHaveTheShortTimeout() async throws {
        let seen = Seen()
        let clock = clock
        let s = try SignInSession(server: fake.address, store: store, now: { clock.now }, timeout: 7, sending: { seen.add($0) })
        try await signIn(s)
        _ = try await s.me()
        clock.advance(900)
        _ = try await s.accessToken()
        let api = try await s.discovery().apiBase
        _ = try await s.send(URLRequest(url: api.appendingPathComponent("other")))
        _ = try await s.signOut()
        let own = seen.all.filter { !$0.path.hasSuffix("/other") }
        XCTAssertEqual(Set(own.map { $0.path.split(separator: "/").last.map(String.init) ?? "" }),
                       ["discovery", "token", "me", "revoke"])
        for request in own { XCTAssertEqual(request.timeout, 7, request.path) }
        XCTAssertEqual(seen.all.first { $0.path.hasSuffix("/other") }?.timeout, 60, "the caller's own is left alone")
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(path: String, timeout: TimeInterval)] = []
        var all: [(path: String, timeout: TimeInterval)] { lock.lock(); defer { lock.unlock() }; return list }
        func add(_ r: URLRequest) { lock.lock(); list.append((r.url?.path ?? "", r.timeoutInterval)); lock.unlock() }
    }

    // MARK: The store

    private func mode(_ path: String) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue
    }

    func testTheFileAndItsDirectoryArePrivate() async throws {
        let s = try await signedIn()
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(dir + "/sign-in"), 0o700)
        chmod(file, 0o644)
        chmod(dir + "/sign-in", 0o755)
        _ = try await s.accessToken()
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(dir + "/sign-in"), 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir + "/sign-in"), ["tokens.json"])
    }

    func testSymlinksAreNotFollowed() async throws {
        let target = dir + "/victim"
        try Data("untouched".utf8).write(to: URL(fileURLWithPath: target))
        try FileManager.default.createDirectory(atPath: dir + "/sign-in", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
        XCTAssertThrowsError(try store.entry("x"))
        XCTAssertThrowsError(try store.set(nil, for: "x"))
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "untouched")

        try FileManager.default.createDirectory(atPath: dir + "/real", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/linked", withDestinationPath: dir + "/real")
        XCTAssertThrowsError(try TokenStore(directory: dir + "/linked").entry("x"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir + "/real"), [])
    }

    private func sample(_ id: String, at time: TimeInterval = 1) -> SignInEntry {
        SignInEntry(accessToken: id, refreshToken: id, expiresAt: Date(timeIntervalSince1970: time),
                    refreshAt: Date(timeIntervalSince1970: time), signInID: id, clientID: "a", deviceName: "d")
    }

    func testAnEntryThatCannotBeReadIsLeftAsItIs() throws {
        let fine = sample("1", at: 1_766_400_000.123456)
        try store.set(fine, for: "https://a.example")
        var all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any])
        all["https://b.example"] = ["accessToken": "kept", "later": true]
        all["https://c.example"] = 5
        try JSONSerialization.data(withJSONObject: all).write(to: URL(fileURLWithPath: file))

        XCTAssertEqual(try store.entry("https://a.example"), fine)
        XCTAssertNil(try store.entry("https://b.example"))
        XCTAssertNil(try store.entry("https://c.example"))
        try store.set(sample("2"), for: "https://d.example")
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any])
        XCTAssertEqual((after["https://b.example"] as? [String: Any])?["accessToken"] as? String, "kept")
        XCTAssertEqual(after["https://c.example"] as? Int, 5)
        XCTAssertEqual(try store.entry("https://a.example"), fine)
    }

    func testAStoreWritesUnderTheProcessWideLock() throws {
        let store = store
        let ran = DispatchSemaphore(value: 0)
        store.writing = {
            if TokenStore.lock.try() {
                TokenStore.lock.unlock()
                XCTFail("written without the lock")
            }
            ran.signal()
        }
        try store.set(sample("1"), for: "https://a.example")
        XCTAssertEqual(ran.wait(timeout: .now()), .success)
    }

    func testOneEntryPerServerAndADamagedFile() throws {
        func entry(_ id: String) -> SignInEntry { sample(id) }
        try store.set(entry("1"), for: "https://a.example")
        try store.set(entry("2"), for: "https://b.example")
        try store.set(entry("3"), for: "https://a.example")
        XCTAssertEqual(try store.entry("https://a.example"), entry("3"))
        XCTAssertEqual(try store.entry("https://b.example"), entry("2"))
        try store.set(nil, for: "https://a.example")
        XCTAssertNil(try store.entry("https://a.example"))
        try Data("{".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertNil(try store.entry("https://b.example"))
    }

    func testAPairThatCannotBeSavedIsNotHandedOut() async throws {
        let s = try await signedIn()
        clock.advance(900)
        // Something that is not the token file in its place, while the refresh is under way.
        let (gate, tasks) = await crowd(s, 1)
        let kept = try Data(contentsOf: URL(fileURLWithPath: file))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createDirectory(atPath: file + "/blocked", withIntermediateDirectories: true)
        fake.set { $0.hold = nil }
        gate.signal()
        let result = await tasks[0].result
        XCTAssertThrowsError(try result.get()) {
            guard case .storage = $0 as? SignInError else { return XCTFail("\($0)") }
        }
        try FileManager.default.removeItem(atPath: file)
        try kept.write(to: URL(fileURLWithPath: file))
        let token = try await s.accessToken()
        XCTAssertEqual(try entry()?.accessToken, token)
        XCTAssertEqual(fake.grants("refresh_token"), 1, "the pair was kept, not asked for again")
    }

    // MARK: No token anywhere it could be read

    func testNoTokenInAnyErrorOrDescription() async throws {
        let s = try await signedIn()
        let tokens = [try XCTUnwrap(entry()?.accessToken), try XCTUnwrap(entry()?.refreshToken)]
        var errors: [Error] = []
        fake.set { $0.reauthOnMe = true }
        errors.append(await failure { try await s.me() }!)
        fake.set { $0.reauthOnMe = false; $0.meStatus = 503 }
        errors.append(await failure { try await s.me() }!)
        clock.advance(900)
        fake.set { $0.meStatus = nil; $0.tokenFailures = [(500, nil)] }
        errors.append(await failure { try await s.accessToken() }!)
        fake.endAll()
        errors.append(await failure { try await s.accessToken() }!)
        var text = errors.map { "\($0) \($0.localizedDescription) \(String(reflecting: $0)) \(loggable($0))" }.joined()
        dump(s, to: &text)
        dump(store, to: &text)
        let listener = try LoopbackReturn()
        defer { listener.cancel() }
        listener.expect(state: "LISTENER-SECRET")
        dump(listener, to: &text)
        text += String(reflecting: s)
        for token in tokens + ["SECRET"] { XCTAssertFalse(text.contains(token), text) }
    }

    // MARK: The loopback listener

    /// Sends raw bytes and reads until the listener closes.
    private func talk(_ redirectURI: String, _ request: String) -> String {
        let port = URL(string: redirectURI)!.port!
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return "no connection" }
        guard LoopbackSocket.withoutSIGPIPE(fd) else { return "" }
        LoopbackSocket.write(fd, request)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func get(_ redirectURI: String, _ target: String) -> String {
        talk(redirectURI, "GET \(target) HTTP/1.1\r\nHost: x\r\n\r\n")
    }

    func testTheListenerWaitsThroughStrayAndForgedRequests() async throws {
        let listener = try LoopbackReturn(requestTimeout: 1)
        listener.expect(state: "right")
        XCTAssertTrue(listener.redirectURI.hasPrefix("http://127.0.0.1:"))
        XCTAssertTrue(get(listener.redirectURI, "/favicon.ico").hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(get(listener.redirectURI, "/callback/x?state=right").hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(talk(listener.redirectURI, "nonsense\r\n\r\n").hasPrefix("HTTP/1.1 400"))
        XCTAssertTrue(talk(listener.redirectURI, "POST /callback?state=right HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 400"))
        for bad in ["/callback", "/callback?state=wrong&code=c", "/callback?state=right&state=right", "/callback?state=%zz"] {
            XCTAssertTrue(get(listener.redirectURI, bad).hasPrefix("HTTP/1.1 400"), bad)
        }
        // Too big: closed without an answer (or reset).
        XCTAssertFalse(get(listener.redirectURI, "/callback?state=right&x=" + String(repeating: "a", count: 70_000)).contains("200 OK"))
        // Never finished: closed when its time is up.
        XCTAssertEqual(talk(listener.redirectURI, "GET /callback?state=right"), "")
        let page = get(listener.redirectURI, "/callback?state=right&code=%3Cscript%3E&iss=i")
        XCTAssertTrue(page.hasPrefix("HTTP/1.1 200"))
        XCTAssertFalse(page.contains("script") || page.contains("right"), "the query is not reflected")
        let got = try await listener.result()
        XCTAssertEqual(got.values["code"], "<script>")
    }

    func testTheListenerTimesOutAndIsCancelled() async throws {
        let slow = try LoopbackReturn(timeout: 0.2)
        await expect(.timedOut) { try await slow.result() }

        let cancelled = try LoopbackReturn()
        cancelled.cancel()
        await expect(.cancelled) { try await cancelled.result() }

        let listener = try LoopbackReturn()
        let waiting = Task { try await listener.result() }
        waiting.cancel()
        await expect(.cancelled) { try await waiting.value }
    }

    func testSignInThroughTheListener() async throws {
        let s = try session()
        let listener = try LoopbackReturn()
        let attempt = try await s.start(appName: "a", deviceName: "d", redirectURI: listener.redirectURI)
        listener.expect(state: attempt.state)
        let query = try XCTUnwrap(fake.consent(attempt.url))
        XCTAssertTrue(get(listener.redirectURI, "/callback?" + query).hasPrefix("HTTP/1.1 200"))
        try await s.finish(attempt, try await listener.result())
        _ = try await s.me()
    }
}
#endif
