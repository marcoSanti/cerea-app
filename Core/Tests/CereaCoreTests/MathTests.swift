import XCTest
@testable import CereaCore

final class MathTests: XCTestCase {
    private func line(_ source: String) -> String? {
        guard let runs = MathParser.parse(source).flatMap(MathText.runs) else { return nil }
        var parts: [(levels: [Int], text: String)] = []
        for run in runs {
            if parts.last?.levels == run.levels { parts[parts.count - 1].text += run.text } else { parts.append((run.levels, run.text)) }
        }
        return parts.map { part in part.levels.reversed().reduce(part.text) { $1 == 1 ? "^{\($0)}" : "_{\($0)}" } }
            .joined().replacingOccurrences(of: "\u{2009}", with: " ")
    }

    func testCommonFormulasOnALine() {
        XCTAssertEqual(line("E = mc^2"), "E = mc^{2}")
        XCTAssertEqual(line(#"\alpha_i + \beta^{n-1}"#), "α_{i} + β^{n−1}")
        XCTAssertEqual(line(#"\frac{a+b}{2}"#), "(a + b)/2")
        XCTAssertEqual(line(#"\sqrt{x}"#), "√x")
        XCTAssertEqual(line("-x"), "−x")
        XCTAssertEqual(line(#"\sin x \leq 1"#), "sin x ≤ 1")
        XCTAssertEqual(line(#"\mathbb{R}^n"#), "ℝ^{n}")
        XCTAssertEqual(line("x_{12}^2"), "x_{12}^{2}")
        XCTAssertEqual(line(#"\ce{2H2 + O2 -> 2H2O}"#)?.replacingOccurrences(of: " ", with: ""), "2H_{2}+O_{2}→2H_{2}O")
        XCTAssertEqual(line(#"\ce{SO4^2-}"#), "SO_{4}^{2−}")
        XCTAssertNil(line(#"\begin{pmatrix}1&0\\0&1\end{pmatrix}"#), "a matrix needs lines of its own")
    }

    func testScriptsOnScriptsRootsAndFractions() {
        XCTAssertEqual(line("x^{y^2}"), "x^{y}^{^{2}}")
        XCTAssertEqual(line("e^{x_i}"), "e^{x}^{_{i}}")
        XCTAssertEqual(line("{x^2}^3"), "(x^{2})^{3}")
        XCTAssertEqual(line(#"\sqrt{x}^2"#), "(√x)^{2}")
        XCTAssertEqual(line(#"\sqrt{x^2}"#), "√x^{2}")
        XCTAssertEqual(line(#"\frac{a}{b}^2"#), "(a/b)^{2}")
        XCTAssertEqual(line("{a+b}^2"), "(a + b)^{2}")
        XCTAssertEqual(line(#"{}^{14}C"#), "^{14}C")
        XCTAssertEqual(line(#"\ce{A <-> B}"#)?.replacingOccurrences(of: " ", with: ""), "A↔B")
        XCTAssertEqual(line(#"\ce{A <=> B}"#)?.replacingOccurrences(of: " ", with: ""), "A⇌B")
    }

    func testRowsAndCellsAreBoundedEverywhere() {
        let rows = String(repeating: #"a \\ "#, count: 61), cells = String(repeating: "a & ", count: 30)
        for source in [rows + "a", cells, #"\left( "# + rows + #"a \right)"#, #"\left( "# + cells + #"\right)"#,
                       #"\begin{matrix}"# + cells + #"\end{matrix}"#] {
            XCTAssertNil(MathParser.parse(source), source)
        }
        XCTAssertNotNil(MathParser.parse(String(repeating: #"a \\ "#, count: 60)))
    }

    func testAFormulaWithoutItsEndDoesNotTakeTheRest() {
        XCTAssertEqual(MarkdownBlock.parse("$$ is the shell's PID\n\nNext."),
                       [.paragraph("$$ is the shell's PID"), .paragraph("Next.")])
        XCTAssertEqual(MarkdownBlock.parse("\\[\nx = 1\n\nNext."), [.paragraph("\\[\nx = 1"), .paragraph("Next.")])
        XCTAssertEqual(MarkdownBlock.parse("$$\nx = 1\n$$."), [.math("x = 1"), .paragraph(".")])
        XCTAssertEqual(MarkdownBlock.parse("$$\nx\n$$ where x is\n\nMore."),
                       [.math("x"), .paragraph("where x is"), .paragraph("More.")])
        XCTAssertEqual(MarkdownBlock.parse("$$ is PID\n\nSee $$x$$"), [.paragraph("$$ is PID"), .paragraph("See $$x$$")])
        XCTAssertEqual(MarkdownBlock.parse("$$\na\n\nb\n$$"), [.math("a\n\nb")])
        XCTAssertEqual(MarkdownBlock.parse("$$\ny\n```\ncode\n```"), [.paragraph("$$\ny"), .code(language: "", text: "code")])
        // Still being written: it waits.
        XCTAssertEqual(MarkdownBlock.parse("Then:\n$$\nx + 1"), [.paragraph("Then:"), .math("x + 1")])
        XCTAssertEqual(MarkdownBlock.parse("$$\nx\n\n"), [.math("x")])
        XCTAssertTrue(MarkdownBlock.endsInCode("$$ PID\n\n```\nx"))
        XCTAssertFalse(MarkdownBlock.endsInCode("$$\n```\nx\n```"))
    }

    func testLongHostileTextIsReadInLinearTime() {
        let many = 20_000
        let texts = [
            String(repeating: "$a ", count: many), String(repeating: "\\( ", count: many),
            (1...600).map { String(repeating: "`", count: $0) }.joined(separator: " "),
            String(repeating: "](", count: many), String(repeating: "$$ a\n", count: many),
            String(repeating: "\\[ a\n", count: many), "|" + String(repeating: " $x$ |", count: many),
            String(repeating: "- item\n", count: many), String(repeating: "> words\n", count: many),
            String(repeating: "| a | $b$ |\n", count: many),
        ]
        let start = Date()
        for text in texts {
            _ = MarkdownGroup.group(MarkdownBlock.parse(text))
            _ = MathSpans.extract(text)
        }
        _ = MathParser.parse(String(repeating: "x", count: 3999)).flatMap(MathText.runs)
        // Generous: each of these took minutes, or would, when read in quadratic time.
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }

    func testAddressesAreNotMaths() {
        func sources(_ text: String) -> [String] { MathSpans.extract(text).found.map(\.source) }
        XCTAssertEqual(sources("[a](https://x.example/?q=$a$) b"), [])
        XCTAssertEqual(sources("see https://x.example/$a$ now"), [])
        XCTAssertEqual(sources("$5, see [the list](/l?a=b$) then"), [])
        XCTAssertEqual(sources("[$x$](https://x.example/(y)$) and $y$"), ["x", "y"])
    }

    func testStructures() {
        XCTAssertEqual(MathParser.parse(#"\sum_{i=0}^n i"#),
                       .row([.scripts(base: .atom("∑", .large), sub: .row([.atom("i", .variable), .atom("=", .spaced), .atom("0", .upright)]),
                                      sup: .atom("n", .variable), limits: true), .atom("i", .variable)]))
        guard case .grid(let rows, "(", ")", .center)? = MathParser.parse(#"\begin{pmatrix}1&0\\0&1\\\end{pmatrix}"#) else { return XCTFail() }
        XCTAssertEqual(rows.count, 2)
        guard case .fenced("(", .fraction, ")")? = MathParser.parse(#"\left( \frac{1}{2} \right)"#) else { return XCTFail() }
        guard case .grid(let lines, "", "", .pairs)? = MathParser.parse(#"a &= b \\ &= c"#) else { return XCTFail() }
        XCTAssertEqual(lines.count, 2)
    }

    func testWhatItDoesNotKnowStaysSource() {
        for source in [#"\unknown{x}"#, #"\frac{1}"#, "{x", "x}", #"\left( x"#, #"\begin{tikz}\end{tikz}"#, "x_1_2"] {
            XCTAssertNil(MathParser.parse(source), source)
        }
    }

    func testHostileTextIsBounded() {
        XCTAssertNil(MathParser.parse(String(repeating: "{", count: 3000)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\sqrt"#, count: 700)))
        XCTAssertNil(MathParser.parse(String(repeating: "x^", count: 1500) + "x"))
        XCTAssertNil(MathParser.parse(String(repeating: #"\left("#, count: 500)))
        XCTAssertNil(MathParser.parse(String(repeating: #"\begin{matrix}"#, count: 200)))
        XCTAssertNil(MathParser.parse(String(repeating: "x", count: 5000)))
    }

    func testFindingFormulasInText() {
        func sources(_ text: String) -> [String] { MathSpans.extract(text).found.map(\.source) }
        XCTAssertEqual(sources(#"Let $x$ and \(y_1\), then $$z$$."#), ["x", "y_1", "z"])
        XCTAssertEqual(sources("It costs $5 and $10 today."), [])
        XCTAssertEqual(sources("Use `$PATH` and ``a ` $b$`` here"), [])
        XCTAssertEqual(sources(#"A \$ sign, $a \$ b$"#), [#"a \$ b"#])
        XCTAssertEqual(MathSpans.extract("a $x_1$ b").text, "a \(MathSpans.mark(0)) b")
    }

    func testBlocks() {
        XCTAssertEqual(MarkdownBlock.parse("$$x^2$$"), [.math("x^2")])
        XCTAssertEqual(MarkdownBlock.parse("\\[\na\n\\]"), [.math("a")])
        XCTAssertEqual(MarkdownBlock.parse("$$ a\nb $$\nafter"), [.math("a\nb"), .paragraph("after")])
        XCTAssertEqual(MarkdownBlock.parse("$$a$$ and $$b$$"), [.paragraph("$$a$$ and $$b$$")])
        XCTAssertEqual(MarkdownBlock.parse("| $|x|$ | b |"), [.table([["$|x|$", "b"]])])
    }
}
