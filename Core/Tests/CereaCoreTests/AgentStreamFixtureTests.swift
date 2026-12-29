import Foundation
import XCTest
@testable import CereaCore

/// The recorded agent streams in Fixtures/agents (scripts/real-server/agent-check.mjs) are whole:
/// they parse, and hold what a test of the fold expects of them.
final class AgentStreamFixtureTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/agents")

    private func events(_ name: String) throws -> [(event: ServerSentEvent, data: [String: Any])] {
        var reader = ServerSentEventReader()
        return try Data(contentsOf: Self.folder.appendingPathComponent(name + ".sse"))
            .compactMap { reader.feed($0) }
            .map { event in
                let data = try JSONSerialization.jsonObject(with: Data(event.data.utf8))
                return (event, try XCTUnwrap(data as? [String: Any], "\(name): \(event.event)"))
            }
    }

    private func names(_ name: String) throws -> Set<String> { Set(try events(name).map(\.event.event)) }

    private func approvals(_ name: String) throws -> [String] {
        try events(name).compactMap { ($0.data["approval"] as? [String: Any])?["state"] as? String }
    }

    func testTheRecordingsHoldEachStep() throws {
        XCTAssertTrue(try names("open").isSuperset(of: ["reset", "ready", "caughtUp"]))
        XCTAssertTrue(try names("reply").isSuperset(of: ["message", "partStart", "partDelta", "partEnd", "state"]))
        XCTAssertEqual(try approvals("edit-approval"), ["checking", "open", "closed"])
        XCTAssertEqual(try approvals("shell-approval"), ["checking", "open", "closed"])
        XCTAssertTrue(try names("stop").contains("state"))
        XCTAssertTrue(try names("subagent").contains("subagent"))
        XCTAssertTrue(try names("resumed-after-a-turn").isSuperset(of: ["reset", "message", "ready"]))
    }

    /// Cut in the middle of a reply and resumed with `Last-Event-ID`: no reset, the message as it
    /// then was, then the rest of it.
    func testTheResumedReplyIsWhole() throws {
        let before = try events("long-before-cut")
        XCTAssertNotNil(before.last { $0.event.id != nil })
        let after = try events("long-resumed")
        XCTAssertFalse(after.contains { $0.event.event == "reset" })
        var text = ""
        for (event, data) in after {
            if event.event == "message", let message = data["message"] as? [String: Any],
               message["role"] as? String == "assistant" {
                text = (message["parts"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            } else if event.event == "partDelta" {
                text += data["text"] as? String ?? ""
            }
        }
        XCTAssertEqual(text, (0..<120).map { "word-\($0) " }.joined())
    }
}
