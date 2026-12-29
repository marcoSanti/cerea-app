import XCTest
@testable import CereaCore

final class CodeFenceTests: XCTestCase {
    func testAFileNameIsReadInItsForms() {
        XCTAssertEqual(CodeFence("markdown title=report.md").fileName, "report.md")
        XCTAssertEqual(CodeFence("markdown title=report.md").language, "markdown")
        XCTAssertEqual(CodeFence(#"csv file="my data.csv" extra"#).fileName, "my data.csv")
        XCTAssertEqual(CodeFence("FILENAME = 'a.txt'").fileName, "a.txt")
        XCTAssertEqual(CodeFence("FILENAME = 'a.txt'").language, "")
    }

    func testOrdinaryFencesNameNothing() {
        for info in ["python", "", "python subtitle=x", "notfile=x", "js title="] {
            XCTAssertNil(CodeFence(info).fileName, info)
            XCTAssertEqual(CodeFence(info).language, info)
        }
    }

    func testADownloadNameCannotLeaveItsFolder() {
        XCTAssertEqual(CodeFence("sh title=../../.zshrc").downloadName, "_.._.zshrc")
    }

    func testWhatCanBePreviewed() {
        XCTAssertEqual(CodeFence("mermaid").preview(of: "graph TD; A-->B"), .mermaid)
        XCTAssertEqual(CodeFence("html").preview(of: "\n <!DOCTYPE html>\n<p>"), .html)
        XCTAssertNil(CodeFence("html").preview(of: "<div>part of a page</div>"))
        XCTAssertEqual(CodeFence("xml").preview(of: "<?xml version=\"1.0\"?>\n<svg viewBox='0 0 1 1'/>"), .svg)
        XCTAssertNil(CodeFence("").preview(of: "<svgx>"))
        XCTAssertNil(CodeFence("python").preview(of: "print('<!doctype html>')"))
    }

    func testSizes() {
        XCTAssertEqual(CodeFence.size("abc"), "3 B")
        XCTAssertEqual(CodeFence.size(String(repeating: "a", count: 2048)), "2.0 KB")
    }
}
