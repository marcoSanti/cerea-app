#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class CodeArtifactsTests: CodeModelCase {
    func testListsCopiesAndPagesOn() async {
        server.on("GET /agents/artifacts",
            Scripted.json(["items": [["id": "a", "path": "out/report.md", "versions": [
                ["id": "v2", "size": 3, "createdAt": "2026-01-02T00:00:00Z"],
                ["id": "v1", "size": 2, "createdAt": "2026-01-01T00:00:00Z"]]]], "nextCursor": "c"]),
            Scripted.json(["items": [["id": "b", "path": "plot.png", "versions": []]], "nextCursor": NSNull()]))
        let model = SessionArtifactsModel(context, ref: AgentRef(computer: "pc", agent: "s"))
        await model.load()
        XCTAssertEqual(model.items.first?.name, "report.md")
        XCTAssertEqual(model.items.first?.latest?.id, "v2")
        await model.more()
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])
        XCTAssertNil(model.next)
    }
}
#endif
