import XCTest
@testable import CereaCore

final class LivePreviewTests: XCTestCase {
    func testADrawingIsDrawnAtMostOnceASecond() {
        XCTAssertEqual(LivePreview.delay(kind: .svg, content: "<svg>", complete: false, sinceLast: nil), 0)
        XCTAssertEqual(LivePreview.delay(kind: .mermaid, content: "graph TD", complete: false, sinceLast: 0.25), 0.75)
        XCTAssertEqual(LivePreview.delay(kind: .svg, content: "<svg>", complete: false, sinceLast: 3), 0)
    }

    func testAPageWaitsForAPauseAndForItsScripts() {
        XCTAssertEqual(LivePreview.delay(kind: .html, content: "<p>a", complete: false, sinceLast: 5), 1)
        XCTAssertNil(LivePreview.delay(kind: .html, content: "<p><script>let a", complete: false, sinceLast: nil))
        XCTAssertNil(LivePreview.delay(kind: .html, content: "<script src=x></script><SCRIPT type=module>x", complete: false, sinceLast: 5))
        XCTAssertEqual(LivePreview.delay(kind: .html, content: "<script>1</script>", complete: false, sinceLast: nil), 0)
    }

    func testWhatIsWholeIsDrawnAtOnceAndComponentsOnlyThen() {
        XCTAssertEqual(LivePreview.delay(kind: .html, content: "<script>", complete: true, sinceLast: 0), 0)
        XCTAssertNil(LivePreview.delay(kind: .react, content: "x", complete: false, sinceLast: nil))
        XCTAssertNil(LivePreview.delay(kind: .slides, content: "# a", complete: false, sinceLast: nil))
        XCTAssertEqual(LivePreview.delay(kind: .react, content: "x", complete: true, sinceLast: nil), 0)
    }
}
