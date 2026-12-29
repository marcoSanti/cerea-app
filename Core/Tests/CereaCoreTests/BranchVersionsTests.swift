#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// Versions of an artifact where Try Again made branches, on servers that count them on a branch.
@MainActor
final class BranchVersionsTests: APITestCase {
    private let sent = Asked()

    private func create(_ id: String, _ text: String, type: String) -> MessagePart {
        var part = MessagePart(id: "p-\(id)", type: .artifact, text: text, complete: true)
        part.identifier = id; part.operation = Open(.create); part.artifactType = type
        return part
    }

    private func message(_ id: String, _ parts: [MessagePart], role: MessageRole = .assistant) -> Message {
        Message(id: id, role: role, parts: parts, status: .done)
    }

    private func edit(_ id: String, from: String?) throws -> ArtifactHandEdit {
        let tail = from.map { #","branchId":"\#($0)""# } ?? ""
        return try decodeJSON(ArtifactHandEdit.self, from: Data(#"{"id":"\#(id)","identifier":"a","content":"\#(id)"\#(tail)}"#.utf8))
    }

    func testAnEditOfOneBranchCountsOnlyThere() async throws {
        var first = message("m1", [create("a", "x", type: "markdown")])
        first.artifactEdits = [try edit("e1", from: "u2"), try edit("e2", from: "u9"), try edit("e3", from: nil)]
        var builder = TranscriptBuilder()
        let shown = [first, message("u2", [], role: .user)]
        let items = builder.build(tree: MessageTree(), path: shown).items
        let versions = try XCTUnwrap(items.artifact("a")).versions
        XCTAssertEqual(versions.map(\.content), ["x", "e1", "e3"])
        XCTAssertEqual(versions.map(\.number), [1, 2, 3])
        XCTAssertEqual(versions.map(\.countedFrom), ["m1", "u2", "m1"])
        // Kept on a shared answer, it is another branch's all the same.
        XCTAssertEqual(ChatItems.identifiers(in: [first], outside: ["m1", "u2"]), ["a"])
        XCTAssertEqual(ChatItems.identifiers(in: [first], outside: ["m1", "u2", "u9"]), [])
    }

    func testWhatOtherBranchesHoldIsReachableWhereTheServerCountsByBranch() async {
        let shared = message("m1", [create("a", "x", type: "markdown")])
        var items = ChatItems()
        items.apply(shared)
        items.elsewhere = ["a"]
        XCTAssertNil(items.editable("a"))
        items.countsByBranch = true
        XCTAssertTrue(items.numbersMatch("a"))
        XCTAssertNotNil(items.editable("a"))
        XCTAssertFalse(items.heldElsewhere("a"))
        items.whole = false
        XCTAssertFalse(items.numbersMatch("a"))
    }

    func testTheContractSaysWhetherTheServerCountsByBranch() async throws {
        for (name, expected) in [("messageId", true), ("format", false)] {
            routes { r in
                guard r.route == "/openapi.json" else { return nil }
                return .json(#"{"openapi":"3.1.0","paths":{"/api/v3/conversations/{id}/documents/export":{"get":{"parameters":[{"name":"identifier"},{"name":"\#(name)"}]}}}}"#)
            }
            let does = try await client.countsVersionsByBranch()
            XCTAssertEqual(does, expected)
        }
    }

    func testSavingSharingAndExportingNameTheirMessages() async throws {
        routes { [sent] r in
            sent.add(["route": r.route, "path": r.path, "body": r.body])
            if r.route.hasSuffix("/documents/versions") { return .json(#"{"version":2,"unchanged":false}"#) }
            if r.route.hasPrefix("/shares") {
                return .json(#"{"share":{"id":"s1","title":"t","artifactId":"a","source":"conversation","audience":"signed_in","status":"active","views":0},"onAppOrigin":true}"#)
            }
            if r.route.contains("/documents/export") { return .init(body: Data("PK".utf8)) }
            return nil
        }
        func body() throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data((sent.last?["body"] ?? "").utf8)) as? [String: Any])
        }
        let version = ArtifactVersion(type: .markdown, title: "Doc", content: "one", change: .create, number: 1, messageID: "m1")
        let editor = DocumentEditor(PageContext(client: client, engine: nil), conversation: "c", identifier: "a",
                                    version: version, leaf: "m7")
        editor.text = "two"
        let saved = await editor.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(try body()["leafId"] as? String, "m7")
        XCTAssertEqual(try body()["messageId"] as? String, "m1")

        _ = try await client.exportDocument(conversation: "c", identifier: "a", version: 2, format: "docx", message: "u2")
        XCTAssertEqual(sent.last?["path"]?.contains("messageId=u2"), true)

        let target = ShareTarget(.artifact(conversation: "c", identifier: "a", version: 1, latest: 2,
                                           message: "m1", latestMessage: "u2"), title: "Doc")
        XCTAssertEqual(target.body["messageId"], .string("m1"))
        _ = try await client.updateSharedLink("s1", toLatest: true, latestMessage: "u2")
        XCTAssertEqual(try body()["messageId"] as? String, "u2")
        _ = try await client.updateSharedLink("s1", latestMessage: "u2", rotate: true)
        XCTAssertNil(try body()["messageId"])
    }
}
#endif
