import XCTest
@testable import CereaCore

final class AnswerLimitsTests: XCTestCase {
    private func problem(_ value: String, _ limits: AnswerLimits) -> AnswerProblem? {
        AnswerRules.problem([value], limits)
    }

    func testNumbers() {
        let whole = AnswerLimits(number: true, integer: true, minimum: 1, maximum: 10)
        XCTAssertNil(problem("7", whole))
        XCTAssertEqual(problem("0", whole), .below(1))
        XCTAssertEqual(problem("11", whole), .above(10))
        XCTAssertEqual(problem("2.5", whole), .notWhole)
        XCTAssertEqual(problem("seven", whole), .notNumber)
        XCTAssertNil(AnswerRules.problem(["2,5"], AnswerLimits(number: true), locale: Locale(identifier: "de_DE")))
    }

    func testAGroupedNumberIsNotGuessedAt() {
        let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        for typed in ["1,000", "12,345.6", "1,5", "1 000", "inf", "0x1A", ""] {
            XCTAssertNil(AnswerRules.number(typed, locale: english), typed)
        }
        for typed in ["1.000", "12.345,6", "1,000.5"] { XCTAssertNil(AnswerRules.number(typed, locale: german), typed) }
        XCTAssertEqual(AnswerRules.number(" 1000.5 ", locale: english), 1000.5)
        XCTAssertEqual(AnswerRules.number("-.5", locale: english), -0.5)
        XCTAssertEqual(AnswerRules.number("1,000", locale: german), 1)
        XCTAssertEqual(AnswerRules.number("1000,5", locale: german), 1000.5)
        XCTAssertEqual(AnswerRules.number("2.5", locale: german), 2.5)
        XCTAssertEqual(AnswerRules.number("0.125", locale: german), 0.125)
        XCTAssertEqual(AnswerRules.problem(["1,000"], AnswerLimits(number: true), locale: english), .notNumber)
    }

    func testSomethingElseIsCutAtWhatTheServerTakes() {
        XCTAssertEqual(AnswerRules.limited(String(repeating: "a", count: 201)).count, 200)
        XCTAssertEqual(AnswerRules.limited("ab👩c", to: 3), "ab")
        XCTAssertEqual(AnswerRules.limited("ab👩c", to: 4), "ab👩")
    }

    func testTextAndFormats() {
        XCTAssertEqual(problem("ab", AnswerLimits(minLength: 3)), .tooShort(3))
        XCTAssertEqual(problem("abcd", AnswerLimits(maxLength: 3)), .tooLong(3))
        let mail = AnswerLimits(format: "email")
        XCTAssertNil(problem("a@example.com", mail))
        XCTAssertEqual(problem("a@", mail), .notMail)
        XCTAssertEqual(problem("a b@example.com", mail), .notMail)
        XCTAssertNil(problem("https://example.com/x", AnswerLimits(format: "uri")))
        XCTAssertEqual(problem("example.com", AnswerLimits(format: "uri")), .notAddress)
    }

    func testDates() {
        XCTAssertNil(problem("2026-03-09", AnswerLimits(format: "date")))
        XCTAssertEqual(problem("9.3.2026", AnswerLimits(format: "date")), .notDate)
        XCTAssertNil(problem("2026-03-09T10:30:00Z", AnswerLimits(format: "date-time")))
        let day = AnswerRules.date("2026-03-09", time: false)!
        XCTAssertEqual(AnswerRules.text(day, time: false), "2026-03-09")
        let moment = AnswerRules.date("2026-03-09T10:30:00Z", time: true)!
        XCTAssertEqual(AnswerRules.text(moment, time: true), "2026-03-09T10:30:00Z")
    }

    func testHowManyAndEmpty() {
        let two = AnswerLimits(minItems: 2, maxItems: 3)
        XCTAssertEqual(AnswerRules.problem(["a"], two), .tooFew(2))
        XCTAssertEqual(AnswerRules.problem(["a", "b", "c", "d"], two), .tooMany(3))
        XCTAssertNil(AnswerRules.problem([], two))
        XCTAssertNil(problem("  ", AnswerLimits(format: "email")))
    }

    @MainActor
    func testAnsweredFormReadsBackByTitle() async throws {
        let json = """
        [{"request":{"elicitationId":"e1","fields":[
            {"name":"when","kind":"string","title":"Date","format":"date"},
            {"name":"size","kind":"select","title":"Size","options":[{"value":"l","label":"Large"}]},
            {"name":"ok","kind":"boolean"}]}},
         {"elicitationId":"e1","action":"accept","content":{"ok":true,"size":"l","when":"2026-03-09"}}]
        """
        let updates = try JSONDecoder().decode([ElicitationUpdate].self, from: Data(json.utf8))
        XCTAssertEqual(TranscriptBuilder.replies(to: "e1", in: updates), [
            LiveReply(label: "Date", text: "2026-03-09"), LiveReply(label: "Size", text: "Large"),
            LiveReply(label: "ok", flag: true)])
        XCTAssertEqual(TranscriptBuilder.replies(to: "other", in: updates), [])
    }
}
