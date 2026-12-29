import XCTest
@testable import CereaCore

final class ExternalLinkTests: XCTestCase {
    func testTheAddressIsSplitAroundTheHostAndShownWhole() {
        let link = ExternalLink("https://example.org:8443/a/b?q=1#c")
        XCTAssertEqual(link?.start, "https://")
        XCTAssertEqual(link?.host, "example.org:8443")
        XCTAssertEqual(link?.rest, "/a/b?q=1#c")
        XCTAssertEqual(link?.address, link?.url.absoluteString)
        XCTAssertEqual(ExternalLink("HTTP://example.org")?.host, "example.org")
    }

    func testMailOnlyWhereItIsAsked() {
        XCTAssertNil(ExternalLink("mailto:someone@example.org"))
        let link = ExternalLink("mailto:someone@example.org", allowsMail: true)
        XCTAssertEqual(link?.isMail, true)
        XCTAssertEqual(link?.address, "mailto:someone@example.org")
    }

    func testNothingElseIsOffered() {
        for href in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "ftp://example.org/x",
                     "tel:+390110000000", "cerea-sealed://page/index.html",
                     "https:", "https://:80/x", "https://trusted.example@evil.example/",
                     "https://user:secret@example.org/", "https:///nohost", "calc.exe", "", "/relative"] {
            XCTAssertNil(ExternalLink(href, allowsMail: true), href)
        }
    }

    func testNoLetterOutsideASCIIIsShownAsItself() throws {
        // A Cyrillic a: Foundation writes the host in ASCII, or it is shown escaped.
        let url = try XCTUnwrap(URL(string: "https://\u{430}pple.example/\u{430}"))
        let link = try XCTUnwrap(ExternalLink(url: url))
        XCTAssertTrue(link.address.unicodeScalars.allSatisfy(\.isASCII), link.address)
    }
}
