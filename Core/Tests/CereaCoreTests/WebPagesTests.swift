import XCTest
@testable import CereaCore

final class WebPagesTests: XCTestCase {
    private func pages(_ json: String) throws -> Me.WebPages {
        try JSONDecoder().decode(Me.self, from: Data(json.utf8)).webPages
    }

    func testBothAddresses() throws {
        let found = try pages(#"{"features":{},"webPages":{"administration":"https://chat.example.org/admin","console":"http://gateway.example.org:8080/console"}}"#)
        XCTAssertEqual(found.administration?.absoluteString, "https://chat.example.org/admin")
        XCTAssertEqual(found.console?.absoluteString, "http://gateway.example.org:8080/console")
    }

    func testAnOlderServerAndNulls() throws {
        for json in [#"{"features":{}}"#, #"{"features":{},"webPages":null}"#,
                     #"{"features":{},"webPages":{"administration":null,"console":null}}"#,
                     #"{"features":{},"webPages":{}}"#, #"{"features":{},"webPages":"yes"}"#] {
            XCTAssertEqual(try pages(json), Me.WebPages(), json)
        }
    }

    func testOnlyWebAddresses() throws {
        for address in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.org", "/admin", "https:", ""] {
            let found = try pages(#"{"features":{},"webPages":{"administration":"\#(address)","console":"https://ok.example.org"}}"#)
            XCTAssertNil(found.administration, address)
            XCTAssertNotNil(found.console, address)
        }
        // One field of the wrong kind leaves the other.
        XCTAssertNotNil(try pages(#"{"features":{},"webPages":{"administration":7,"console":"https://ok.example.org"}}"#).console)
    }
}
