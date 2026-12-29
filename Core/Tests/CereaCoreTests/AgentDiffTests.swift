#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class AgentDiffTests: XCTestCase {
    private func shown(_ hunk: AgentHunk) -> [String] {
        hunk.lines.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }
    }

    private let ten = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"

    func testHunksHaveThreeLinesAroundAndTheirNumbers() {
        let new = ten.replacingOccurrences(of: "line 10\n", with: "ten\nand a half\n")
        let found = LineDiff.hunks(old: ten, new: new)
        XCTAssertEqual(found.added, 2)
        XCTAssertEqual(found.removed, 1)
        XCTAssertEqual(found.hunks.count, 1)
        XCTAssertEqual(shown(found.hunks[0]),
                       [" line 7", " line 8", " line 9", "-line 10", "+ten", "+and a half", " line 11", " line 12", " line 13"])
        XCTAssertEqual(found.hunks[0].lines[0].old, 7)
        XCTAssertEqual(found.hunks[0].lines[3].old, 10)
        XCTAssertNil(found.hunks[0].lines[3].new)
        XCTAssertEqual(found.hunks[0].lines[6].old, 11)
        XCTAssertEqual(found.hunks[0].lines[6].new, 12)
    }

    func testNearChangesShareAHunkAndFarOnesDoNot() {
        let near = ten.replacingOccurrences(of: "line 5\n", with: "x\n").replacingOccurrences(of: "line 11\n", with: "y\n")
        XCTAssertEqual(LineDiff.hunks(old: ten, new: near).hunks.count, 1)
        let far = ten.replacingOccurrences(of: "line 3\n", with: "x\n").replacingOccurrences(of: "line 18\n", with: "y\n")
        let hunks = LineDiff.hunks(old: ten, new: far).hunks
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[1].lines.first?.old, 15)
    }

    func testNewAndDeletedAndSame() {
        XCTAssertEqual(shown(LineDiff.hunks(old: "", new: "a\nb\n").hunks[0]), ["+a", "+b"])
        XCTAssertEqual(shown(LineDiff.hunks(old: "a\r\nb", new: "").hunks[0]), ["-a", "-b"])
        XCTAssertTrue(LineDiff.hunks(old: ten, new: ten).hunks.isEmpty)
        XCTAssertTrue(LineDiff.hunks(old: "", new: "").hunks.isEmpty)
    }

    /// Whatever is made of the two sides, the lines shown of each must be that side's.
    func testRandomEditsAreAlwaysAValidDiff() {
        var random = SystemRandomNumberGeneratorSeeded(seed: 7)
        for _ in 0..<400 {
            let old = (0..<Int.random(in: 0...30, using: &random)).map { _ in String(Int.random(in: 0...6, using: &random)) }
            var new = old
            for _ in 0..<Int.random(in: 0...8, using: &random) {
                if new.isEmpty || Bool.random(using: &random) {
                    new.insert(String(Int.random(in: 0...9, using: &random)), at: Int.random(in: 0...new.count, using: &random))
                } else {
                    new.remove(at: Int.random(in: 0..<new.count, using: &random))
                }
            }
            let found = LineDiff.hunks(old: old.joined(separator: "\n"), new: new.joined(separator: "\n"))
            let oldLines = old == [""] ? [] : old, newLines = new == [""] ? [] : new
            for line in found.hunks.flatMap(\.lines) {
                if let i = line.old { XCTAssertEqual(oldLines[i - 1], line.text) }
                if let j = line.new { XCTAssertEqual(newLines[j - 1], line.text) }
            }
            XCTAssertEqual(oldLines.count - found.removed, newLines.count - found.added)
            // Shortest: what stays is a longest common subsequence.
            var table = [[Int]](repeating: [Int](repeating: 0, count: newLines.count + 1), count: oldLines.count + 1)
            for i in oldLines.indices { for j in newLines.indices {
                table[i + 1][j + 1] = oldLines[i] == newLines[j] ? table[i][j] + 1 : max(table[i][j + 1], table[i + 1][j])
            } }
            XCTAssertEqual(oldLines.count - found.removed, table[oldLines.count][newLines.count], "\(old) \(new)")
        }
    }

    /// 256 KiB, the largest the server sends, rewritten in several ways.
    func testLargeFilesStayFast() {
        let lines = (0..<9000).map { "    let value\($0) = compute(\($0 % 7))" }
        let old = lines.joined(separator: "\n")
        XCTAssertGreaterThan(old.utf8.count, 250_000)
        var edited = lines
        for i in stride(from: 0, to: edited.count, by: 50) { edited[i] = "// changed" }
        let cases = [
            edited.joined(separator: "\n"),
            lines.reversed().joined(separator: "\n"),
            (0..<9000).map { "other \($0)" }.joined(separator: "\n"),
            // Few distinct lines, in another order: nothing to leave out beforehand.
            (0..<9000).map { lines[($0 * 7919) % lines.count] }.joined(separator: "\n"),
        ]
        let started = Date()
        for new in cases {
            let found = LineDiff.hunks(old: old, new: new)
            XCTAssertEqual(9000 - found.removed, 9000 - found.added)
        }
        let braces = (0..<30_000).map { $0 % 3 == 0 ? "{" : "}" }
        _ = LineDiff.hunks(old: braces.joined(separator: "\n"), new: braces.reversed().joined(separator: "\n"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }
}

private struct SystemRandomNumberGeneratorSeeded: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
