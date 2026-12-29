#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class UsageTests: XCTestCase {
    private func summary(_ entries: String, error: String = "") throws -> String? {
        let json = #"{"sections":[{"title":"t",\#(error)"entries":[\#(entries)]}]}"#
        return try JSONDecoder().decode(UsageReport.self, from: Data(json.utf8)).summary?.label
    }

    func testTheFigureMostLikelyToRunOutIsShown() throws {
        let spend = #"{"label":"spend","unit":"EUR","used":3}"#
        let tokens = #"{"label":"tokens","unit":"tokens","used":5,"limit":10}"#
        let group = #"{"label":"group","unit":"EUR","used":1,"limit":9,"scope":"group"}"#
        let mine = #"{"label":"mine","unit":"EUR","used":8,"limit":10,"scope":"user"}"#
        let unread = #"{"label":"unread","unit":"EUR","unknown":true,"limit":5}"#
        XCTAssertEqual(try summary([spend, tokens, group, mine, unread].joined(separator: ",")), "mine")
        XCTAssertEqual(try summary([spend, tokens].joined(separator: ",")), "tokens")
        XCTAssertEqual(try summary(spend), "spend")
        XCTAssertNil(try summary(unread))
        XCTAssertNil(try summary(spend, error: #""error":"no session","#))
    }

    func testNearTheLimitFromFourFifths() throws {
        let entry = try JSONDecoder().decode(UsageReport.Entry.self,
                                             from: Data(#"{"label":"a","unit":"EUR","used":8,"limit":10}"#.utf8))
        XCTAssertTrue(entry.nearLimit)
        XCTAssertTrue(entry.money)
    }
}
#endif
