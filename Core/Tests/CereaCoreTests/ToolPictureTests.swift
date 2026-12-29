import XCTest
@testable import CereaCore

@MainActor
final class ToolPictureTests: XCTestCase {
    func testPicturesTheChatKeepsAreFound() async throws {
        let json = """
        [{"content":[{"type":"text","text":"done"},
            {"type":"image","mimeType":"image/png","omitted":true,"size":1200,"fileId":"f1","versionId":"v1"},
            {"type":"image","mimeType":"image/png","omitted":true,"size":9},
            {"type":"image","mimeType":"image/png","fileId":"f1","versionId":"v1"},
            {"type":"resource","mimeType":"application/pdf","fileId":"f2","versionId":"v2"}]}]
        """
        let outputs = try JSONDecoder().decode([JSONValue].self, from: Data(json.utf8))
        let found = TranscriptBuilder.pictures(outputs)
        XCTAssertEqual(found.map(\.version), ["v1"])
        XCTAssertEqual(found.first?.name, "picture.png")
        XCTAssertEqual(found.first?.size, 1200)
    }
}
