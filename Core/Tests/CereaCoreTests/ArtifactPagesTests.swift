import Foundation
import XCTest
@testable import CereaCore

final class ArtifactPagesTests: XCTestCase {
    private let labels = SealedDocuments.SlideLabels(previous: "Previous", next: "Next", overview: "All", notes: "Notes")

    private func pages() -> [String: String] {
        [
            "svg": SealedDocuments.svg("<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"/>"),
            "mermaid": SealedDocuments.mermaid("graph TD; A-->B; </script><script>x()"),
            "react": SealedDocuments.react("import x from 'y'\nexport default function A() { return <b>`</script>`</b> }"),
            "slides": SealedDocuments.slides("---\ntheme: dracula\n---\n# A $x_1$\n\n|||\n\nb\n\nNote: n\n---\n```\n</textarea>\n```", labels: labels),
            "htmldeck": SealedDocuments.slides("<section onclick=\"x()\"><h1>A</h1></section>", labels: labels),
        ]
    }

    /// Only the hosts the policy allows for scripts are named, and nothing from them but scripts.
    func testPagesLoadScriptsFromTheAllowedSitesOnly() throws {
        let address = try NSRegularExpression(pattern: #"(src|href)="(https?:[^"]+)""#)
        for (name, page) in pages() {
            let ns = page as NSString
            for match in address.matches(in: page, range: NSRange(location: 0, length: ns.length)) {
                XCTAssertEqual(ns.substring(with: match.range(at: 1)), "src", name)
                let url = ns.substring(with: match.range(at: 2))
                XCTAssertTrue(SealedPolicy.scriptHosts.contains { url == $0 || url.hasPrefix($0 + "/") }, "\(name): \(url)")
            }
            XCTAssertFalse(page.contains("<link"), name)
        }
    }

    func testSourceCannotEndItsScript() {
        let all = pages()
        XCTAssertFalse(all["mermaid"]!.contains("</script><script>x()"))
        XCTAssertFalse(all["react"]!.contains("`</script>`"))
        XCTAssertFalse(all["slides"]!.contains("</textarea>\n```"))
        XCTAssertTrue(all["svg"]!.contains("<body><svg "))
        // A deck's own handlers are taken out.
        XCTAssertFalse(all["htmldeck"]!.contains("onclick"))
        // For a check of the scripts' syntax outside.
        if let folder = ProcessInfo.processInfo.environment["CEREA_PAGES"] {
            for (name, page) in all { try? page.write(toFile: folder + "/" + name + ".html", atomically: true, encoding: .utf8) }
        }
    }

    func testADeckIsReadAsTheWebReadsIt() {
        let deck = Deck.parse("\u{FEFF}---\ntitle: \"Q3\"\ntheme: Cerea Dark\naccent: abc\nfont: serif\n---\n---\n# One\n\n---\n\n## Two")
        XCTAssertEqual([deck.title, deck.theme, deck.accent, deck.font], ["Q3", "cerea-dark", "#aabbcc", "serif"])
        XCTAssertEqual(deck.slideCount, 2)
        XCTAssertFalse(deck.isHTML)
        XCTAssertEqual(Deck.parse("---\nnot front matter\n---\n# B").title, nil)
        let html = Deck.parse("<!doctype html><html><section data-theme=\"moon\"><script>x()</script><img src=\"https://e.x/a.png\"></section>")
        XCTAssertTrue(html.isHTML)
        XCTAssertEqual(html.theme, "moon")
        XCTAssertFalse(html.body.contains("script"))
        XCTAssertFalse(html.body.contains("e.x"))
        XCTAssertNil(Deck.logoName("https://example.com/a.png"))
        XCTAssertEqual(Deck.logoName("logo.png"), "logo.png")
        XCTAssertEqual(Deck.parse("`<script>` stays\n\n<script>go()</script>").body, "`<script>` stays")
    }

    func testTwoColumns() {
        let out = Deck.expandColumns("## T\n\nleft\n\n|||\n\nright\n\nNote: n\n\n---\n\n```\n|||\n```")
        XCTAssertTrue(out.contains("## T\n<div class=\"cerea-cols\"><div class=\"cerea-col\">\n\nleft\n\n</div><div class=\"cerea-col\">\n\nright\n\n</div></div>\n\nNote: n"))
        XCTAssertTrue(out.hasSuffix("```\n|||\n```"))
    }

    // The cases of the web's `csv.spec.ts` that matter for a grid and for saving it.
    func testCSV() {
        let table = CSVTable.parse("\u{FEFF}a,b,c\r\n1,\"x,\"\"y\"\"\nz\",\n\n2\r3,4,5,6\n,,\n")!
        XCTAssertEqual(table.header, ["a", "b", "c"])
        XCTAssertEqual(table.rows, [["1", "x,\"y\"\nz", ""], ["2", "", ""], ["3", "4", "5"], ["", "", ""]])
        XCTAssertNil(CSVTable.parse("  \n"))
        XCTAssertEqual(CSVTable.parse("a,\"b")?.header, ["a", "b"])
        XCTAssertEqual(CSVTable(header: ["a", "b "], rows: [["1,2", "q\"q"]]).text(), "a,\"b \"\n\"1,2\",\"q\"\"q\"\n")
        let numbers = CSVTable(header: ["n"], rows: [["10"], ["9"], [""], ["2"]])
        XCTAssertEqual(numbers.shown(filter: "", column: 0, ascending: true), [3, 1, 0, 2])
        XCTAssertEqual(numbers.shown(filter: "", column: 0, ascending: false), [2, 0, 1, 3])
        XCTAssertEqual(numbers.shown(filter: "1", column: nil, ascending: true), [0])
    }
}
