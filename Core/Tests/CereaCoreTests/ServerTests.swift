import XCTest
@testable import CereaCore

final class ServerTests: XCTestCase {
    private func url(_ s: String) -> URL { URL(string: s)! }
    private func server(_ address: String, _ idp: String) -> Server {
        Server(address: url(address), idp: url(idp), name: "x")
    }

    func testNormalize() throws {
        XCTAssertEqual(try Discovery.normalize(" chat.example.org/chat/ ").absoluteString, "https://chat.example.org/chat")
        XCTAssertEqual(try Discovery.normalize("localhost:3000").absoluteString, "http://localhost:3000")
        XCTAssertEqual(try Discovery.normalize("[::1]:3000").absoluteString, "http://[::1]:3000")
        XCTAssertEqual(try Discovery.normalize("https://a.example.org/x?code=1#f").absoluteString, "https://a.example.org/x")
        for bad in ["", "http://chat.example.org", "https://u:p@chat.example.org", "ftp://chat.example.org"] {
            XCTAssertThrowsError(try Discovery.normalize(bad), bad)
        }
    }

    func testOnlyTheServerAndSignInHostsAreAllowed() {
        let s = server("https://chat.example.co.uk/chat", "https://auth.example.co.uk")
        XCTAssertTrue(s.allowsHost("chat.example.co.uk"))
        XCTAssertTrue(s.allowsHost("AUTH.example.co.uk"))
        for h in ["evil.co.uk", "other.example.co.uk", "example.co.uk", "co.uk", "x.chat.example.co.uk", "chat.example.co.uk.evil.org"] {
            XCTAssertFalse(s.allowsHost(h), h)
        }
        // A sibling is trusted only because discovery recorded it.
        XCTAssertFalse(server("https://chat.example.org", "https://chat.example.org").allowsHost("auth.example.org"))
    }

    func testOriginOfAnIPv6Address() {
        XCTAssertEqual(Server.origin(of: url("http://[::1]:3000/chat")), "http://[::1]:3000")
    }

    func testAPortalKeepsOnlyItsOrigin() throws {
        let s = try Discovery.behindPortal(url("https://chat.example.org"), redirectedTo: url("https://auth.example.org/login?rd=abc#x"))
        XCTAssertEqual(s.idp.absoluteString, "https://auth.example.org")
        XCTAssertThrowsError(try Discovery.behindPortal(url("https://chat.example.org"), redirectedTo: url("http://auth.example.org")))
    }

    func testSignInFacts() throws {
        let o = try Discovery.signInOrigin(["issuer": "https://id.example.org/realms/a", "clientId": "c"], host: "h")
        XCTAssertEqual(o.absoluteString, "https://id.example.org")
        XCTAssertThrowsError(try Discovery.signInOrigin(["issuer": "http://id.example.org", "clientId": "c"], host: "h"))
        XCTAssertThrowsError(try Discovery.signInOrigin(["issuer": "https://id.example.org"], host: "h"))
    }

    func testBehindAPortalTheIssuerIsLearntAndThePortalKept() throws {
        let s = server("https://chat.example.org", "https://portal.example.org")
        let learnt = try XCTUnwrap(s.learning(issuer: url("https://id.other.org:8443")))
        for h in ["chat.example.org", "portal.example.org", "id.other.org"] { XCTAssertTrue(learnt.allowsHost(h), h) }
        XCTAssertFalse(learnt.allowsHost("x.id.other.org"))
        XCTAssertNil(learnt.learning(issuer: url("https://id.other.org:8443")))
        XCTAssertNil(s.learning(issuer: url("https://portal.example.org")))
        XCTAssertNil(s.learning(issuer: url("http://localhost:8080")))
        XCTAssertNil(s.learning(issuer: url("http://id.other.org")))
    }

    func testAServerSavedBeforeThereWasAnIssuerStillLoads() throws {
        let old = #"{"address":"https://chat.example.org","idp":"https://auth.example.org","name":"x"}"#
        let s = try JSONDecoder().decode(Server.self, from: Data(old.utf8))
        XCTAssertNil(s.issuer)
    }

    func testCandidates() throws {
        let typed = url("https://example.org")
        XCTAssertEqual(try Discovery.candidates(for: typed, startURL: "/app/home").map(\.absoluteString),
                       ["https://example.org", "https://example.org/app", "https://example.org/chat"])
        XCTAssertEqual(try Discovery.candidates(for: typed, startURL: "https://evil.org/a").count, 2)
        XCTAssertEqual(try Discovery.candidates(for: typed, startURL: "/chat/").count, 2)
    }

    func testNavigationWhenNotSigningIn() {
        let s = server("https://chat.example.org", "https://auth.example.org")
        func go(_ u: String, clicked: Bool = false) -> NavigationVerdict {
            s.navigation(to: url(u), signingIn: false, kind: clicked ? .link : .other)
        }
        XCTAssertEqual(go("https://chat.example.org/x"), .allow)
        XCTAssertEqual(go("https://auth.example.org/x"), .allow)
        XCTAssertEqual(go("about:blank"), .allow)
        XCTAssertEqual(go("https://other.example.org"), .cancel)
        XCTAssertEqual(go("https://other.example.org", clicked: true), .openOutside)
        XCTAssertEqual(go("mailto:a@example.org", clicked: true), .openOutside)
        XCTAssertEqual(go("http://chat.example.org"), .cancel)
        XCTAssertEqual(go("file:///etc/passwd", clicked: true), .cancel)
        // The host on screen earns nothing outside sign-in.
        XCTAssertEqual(s.navigation(to: url("https://other.com"), signingIn: false, kind: .link, shownHost: "other.com"), .openOutside)
    }

    func testSigningInLetsRedirectsAndFormPostsPassThroughOtherHttpsHosts() {
        let s = server("https://chat.example.org", "https://auth.example.org")
        func go(_ u: String) -> NavigationVerdict { s.navigation(to: url(u), signingIn: true, kind: .other) }
        XCTAssertEqual(go("https://login.other.com/a"), .allow)
        XCTAssertEqual(go("http://login.other.com/a"), .cancel)
        XCTAssertEqual(go("http://localhost:1/a"), .cancel)
        // Navigation widens, certificate exceptions do not.
        XCTAssertFalse(s.allowsHost("login.other.com"))
    }

    func testSigningInKeepsLinksAndNewWindowsToKnownHosts() {
        let s = server("https://chat.example.org", "https://auth.example.org")
        for kind in [NavigationKind.link, .newWindow] {
            func go(_ u: String, shown: String? = "login.other.com") -> NavigationVerdict {
                s.navigation(to: url(u), signingIn: true, kind: kind, shownHost: shown)
            }
            XCTAssertEqual(go("https://chat.example.org/a"), .allow)
            XCTAssertEqual(go("https://auth.example.org/a"), .allow)
            XCTAssertEqual(go("https://LOGIN.other.com/a"), .allow)
            XCTAssertEqual(go("https://evil.com/a"), .openOutside)
            XCTAssertEqual(go("https://x.login.other.com/a"), .openOutside)
            XCTAssertEqual(go("https://login.other.com/a", shown: nil), .openOutside)
            XCTAssertEqual(go("http://login.other.com/a"), .openOutside)
            XCTAssertEqual(go("file:///etc/passwd"), .cancel)
        }
        XCTAssertEqual(s.navigation(to: url("data:text/html,x"), signingIn: true, kind: .newWindow), .cancel)
        XCTAssertEqual(s.navigation(to: url("about:blank"), signingIn: true, kind: .newWindow), .cancel)
        XCTAssertEqual(s.navigation(to: url("about:blank"), signingIn: true, kind: .other), .allow)
    }

    func testARedirectOfAClickedLinkIsNotAClick() {
        XCTAssertEqual(NavigationKind.of(newWindow: false, linkActivated: true, redirecting: false), .link)
        XCTAssertEqual(NavigationKind.of(newWindow: false, linkActivated: true, redirecting: true), .other)
        XCTAssertEqual(NavigationKind.of(newWindow: true, linkActivated: true, redirecting: true), .newWindow)
        XCTAssertEqual(NavigationKind.of(newWindow: false, linkActivated: false, redirecting: false), .other)
    }

    func testTheAddressBarShowsOnlyTheHost() {
        let s = server("https://chat.example.org", "https://auth.example.org")
        var bar = s.addressBar(for: url("https://u:p@Auth.example.org:8443/a?code=1"))
        XCTAssertEqual(bar.host, "auth.example.org")
        XCTAssertTrue(bar.known)
        bar = s.addressBar(for: url("https://chat.example.org.evil.com/chat.example.org"))
        XCTAssertEqual(bar.host, "chat.example.org.evil.com")
        XCTAssertFalse(bar.known)
        XCTAssertFalse(s.addressBar(for: url("http://chat.example.org")).known)
        for none in [nil, url("about:blank"), url("data:text/html,x")] {
            XCTAssertFalse(s.addressBar(for: none).known)
            XCTAssertEqual(s.addressBar(for: none).host, "No address")
        }
    }

    func testLogsNeverCarryQueryFragmentOrUser() {
        XCTAssertEqual(loggable(url("https://u:p@auth.example.org:8443/cb?code=SECRET&state=2#token=SECRET")),
                       "https://auth.example.org:8443/cb")
        XCTAssertEqual(loggable(url("data:text/plain,SECRET")), "data:")
        XCTAssertEqual(loggable(url("mailto:a@example.org?body=SECRET")), "mailto:")
        let e = NSError(domain: "d", code: 7, userInfo: [NSLocalizedDescriptionKey: "https://x?code=SECRET"])
        XCTAssertEqual(loggable(e as Error), "d 7")
    }
}
