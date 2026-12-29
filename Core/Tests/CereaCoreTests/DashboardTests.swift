import XCTest
@testable import CereaCore

final class DashboardTests: XCTestCase {
    func testAddressesOfTrackioLinesOnly() {
        let found = Dashboard.extract("""
        * Trackio project initialized
        trackio: view dashboard at https://User-Run.hf.space/?project=a.
        see https://other-space.hf.space
        trackio space https://huggingface.co/spaces/Me/My_Trackio.
        """)
        XCTAssertEqual(found.map(\.url.absoluteString), ["https://user-run.hf.space?project=a", "https://me-my-trackio.hf.space"])
        XCTAssertEqual(found.map(\.label), ["user-run", "Me/My_Trackio"])
    }

    func testALookalikeHostIsNotAdopted() {
        XCTAssertEqual(Dashboard.extract("trackio https://x.hf.space@evil.example/ and https://x.hf.space.evil.example/"), [])
    }

    func testToolOutputOnlyNotTheReplysWords() throws {
        func message(_ tool: String) throws -> Message {
            let json = #"""
            {"id":"m","role":"assistant","createdAt":"2026-12-01T10:00:00Z","parts":[{"id":"p","type":"text","text":"trackio https://said.hf.space"}],
             "updates":[{"id":"u","type":"tool","afterPart":1,"tool":{"uuid":"t","call":{"name":"\#(tool)"},
              "result":{"status":"success","call":{"name":"\#(tool)"},"outputs":[{"text":"trackio https://run.hf.space"}]}}}]}
            """#
            return try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        }
        var items = ChatItems()
        items.apply(try message("hf_jobs"))
        XCTAssertEqual(items.dashboards.map(\.label), ["run"])
        XCTAssertEqual(Dashboard.of(try message("web_search")), [])
    }
}
