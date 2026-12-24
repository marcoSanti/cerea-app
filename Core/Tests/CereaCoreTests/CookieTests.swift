import XCTest
@testable import CereaCore

final class CookieTests: XCTestCase {
    private func server(_ address: String) -> Server {
        Server(address: URL(string: address)!, idp: URL(string: "https://auth.example.org")!, name: "x")
    }

    func testDomainAndHostOnlyCookies() {
        let s = server("https://chat.example.org")
        func takes(_ domain: String) -> Bool { s.takesCookie(domain: domain, path: "/", secure: true) }
        XCTAssertTrue(takes("chat.example.org"))
        XCTAssertTrue(takes("Chat.Example.org"))
        XCTAssertTrue(takes(".chat.example.org"))
        XCTAssertTrue(takes(".example.org"))        // a portal's cookie for the whole site
        for other in ["example.org", "auth.example.org", ".auth.example.org", "login.other.com", ".other.com",
                      ".ample.org", "x.chat.example.org", ".", ""] {
            XCTAssertFalse(takes(other), other)
        }
    }

    func testPaths() {
        let s = server("https://example.org/chat")
        func takes(_ path: String) -> Bool { s.takesCookie(domain: "example.org", path: path, secure: false) }
        for yes in ["/", "", "/chat", "/chat/", "/chat/api"] { XCTAssertTrue(takes(yes), yes) }
        for no in ["/other", "/cha", "/chatter", "/idp/"] { XCTAssertFalse(takes(no), no) }
        XCTAssertTrue(server("https://example.org").takesCookie(domain: "example.org", path: "/x", secure: false))
    }

    func testSecureCookiesNeedASecureServer() {
        XCTAssertTrue(server("http://localhost:3000").takesCookie(domain: "localhost", path: "/", secure: true))
        XCTAssertFalse(server("http://chat.example.org").takesCookie(domain: "chat.example.org", path: "/", secure: true))
        XCTAssertTrue(server("https://[::1]:3000").takesCookie(domain: "::1", path: "/", secure: true))
    }
}
