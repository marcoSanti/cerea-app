#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Against a real Cerea, only when asked for:
///
///     CEREA_SIGNIN_SERVER=https://cerea.example.org swift test --package-path Core --filter SignInReal
///
/// The address to open is printed, with what to do there, each within five minutes: allow, allow
/// again, press "Back to the app", then cancel. With `CEREA_SIGNIN_BROWSER` set to a program, it is
/// run instead, with the address and `allow`, `back` or `cancel` as its arguments.
final class SignInRealTests: XCTestCase {
    func testSignInRefreshAndSignOut() async throws {
        guard let address = ProcessInfo.processInfo.environment["CEREA_SIGNIN_SERVER"].flatMap(URL.init(string:)) else {
            throw XCTSkip("CEREA_SIGNIN_SERVER is not set")
        }
        let dir = NSTemporaryDirectory() + "cereasignin-real-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = TokenStore(directory: dir)
        let session = try SignInSession.shared(server: address, store: store)

        try await signIn(session, renewing: nil)

        let me = try await session.me()
        XCTAssertEqual(me.client?.kind, "app")
        XCTAssertEqual(me.client?.appName, "Cerea core test")
        XCTAssertNotNil(me.user?.id)
        XCTAssertEqual(try store.entry(session.server.absoluteString)?.account?.id, me.user?.id)
        print("signed in to \(me.version ?? "?") as an app; features on: \(me.features.filter(\.value).keys.sorted())")

        // Signing in again for the same sign-in, as after `reauth_required`.
        let first = try XCTUnwrap(store.entry(session.server.absoluteString))
        try await signIn(session, renewing: Reauthentication(maxAge: 600, signInID: first.signInID))
        let renewed = try XCTUnwrap(store.entry(session.server.absoluteString))
        XCTAssertEqual(renewed.signInID, first.signInID)
        XCTAssertNotEqual(renewed.refreshToken, first.refreshToken)
        _ = try await session.me()

        // A refresh: the clock of this session is an hour ahead.
        let later = try SignInSession(server: address, store: store, now: { Date().addingTimeInterval(3600) })
        let before = try XCTUnwrap(store.entry(later.server.absoluteString))
        let token = try await later.accessToken()
        XCTAssertNotEqual(token, before.accessToken)
        _ = try await later.me()
        let after = try XCTUnwrap(store.entry(later.server.absoluteString))
        XCTAssertNotEqual(after.refreshToken, before.refreshToken)
        XCTAssertEqual(after.signInID, before.signInID)

        let out = try await later.signOut()
        XCTAssertEqual(out, .revoked)
        // The server no longer takes either token.
        try store.set(after, for: later.server.absoluteString)

        // The app does not know yet, and asks to renew it.
        await expect(.renewalNotPossible) {
            try await self.signIn(later, renewing: Reauthentication(maxAge: 600, signInID: after.signInID), press: "back")
        }
        try store.set(nil, for: later.server.absoluteString)
        await expect(.cancelled) { try await self.signIn(later, renewing: nil, press: "cancel") }
        XCTAssertNil(try store.entry(later.server.absoluteString))

        // The same server by another name is not the address it calls itself.
        var other = try XCTUnwrap(URLComponents(url: later.server, resolvingAgainstBaseURL: false))
        if let swapped = ["127.0.0.1": "localhost", "localhost": "127.0.0.1"][other.host ?? ""] {
            other.host = swapped
            let wrong = try SignInSession(server: XCTUnwrap(other.url), store: store, now: { Date() })
            await expect(.issuerMismatch) { _ = try await wrong.discovery() }
        }

        try store.set(after, for: later.server.absoluteString)
        let gone = try SignInSession(server: address, store: store, now: { Date() })
        do {
            _ = try await gone.me()
            XCTFail("the revoked sign-in still works")
        } catch {
            XCTAssertEqual(error as? SignInError, .signInRequired)
        }
    }

    private func expect(_ want: SignInError, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("no error, expected \(want)", line: line)
        } catch {
            XCTAssertEqual(error as? SignInError, want, "\(error)", line: line)
        }
    }

    private func signIn(_ session: SignInSession, renewing: Reauthentication?, press: String = "allow") async throws {
        let environment = ProcessInfo.processInfo.environment
        let listener = try LoopbackReturn()
        defer { listener.cancel() }
        let attempt = try await session.start(appName: "Cerea core test", deviceName: "Test computer",
                                              redirectURI: listener.redirectURI, renewing: renewing)
        listener.expect(state: attempt.state)
        var browser: Process?
        // Waited for also when the sign-in is refused.
        defer {
            browser?.waitUntilExit()
            XCTAssertEqual(browser?.terminationStatus ?? 0, 0)
        }
        if let program = environment["CEREA_SIGNIN_BROWSER"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = [attempt.url.absoluteString, press]
            try process.run()
            browser = process
        } else {
            print("Open this address and press \(press):\n\(attempt.url.absoluteString)")
        }
        try await session.finish(attempt, try await listener.result())
    }
}
#endif
