#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

@MainActor
final class WaitingListTests: APITestCase {
    private func approval(_ id: String, _ kind: String, _ extra: String = "") -> String {
        #"{"id":"\#(id)","conversationId":"c1","conversationTitle":"Reports","kind":"\#(kind)","title":"Go?","notes":[],"facts":[],"risks":[],"fields":[],"actions":[{"label":"Deny","action":"decline"},{"label":"Allow","action":"accept","content":{"scope":"once"}}]\#(extra)}"#
    }

    func testChatsAndSessionsAreListedAndAnswered() async {
        let log = Log()
        let chat = approval("a1", "tool"), link = approval("a2", "link", #","url":"https://example.com/in""#)
        let flat = #"{"computerId":"d1","agentId":"s2","rootAgentId":"s1","agentTitle":"Upgrade",\#(approval("q1", "tool").dropFirst())"#
        routes { request in
            if request.method == "POST" {
                log.add("\(request.route) \(request.body)")
                return .json(#"{}"#)
            }
            switch request.route {
            case "/approvals": return .json(#"{"items":[\#(chat),\#(link)]}"#)
            case "/agents/approvals": return .json(#"{"items":[\#(flat)],"complete":true}"#)
            default: return nil
            }
        }
        let model = WaitingListModel(PageContext(client: client, engine: nil), computers: [("d1", "box")])
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["a1", "a2", "d1/s2/q1"])
        XCTAssertEqual(model.items.last?.computer, "box")
        XCTAssertEqual(model.items.last?.place, .session(AgentRef(computer: "d1", agent: "s2")))
        XCTAssertFalse(model.incomplete)

        let allow = model.items[0].card.actions[1].id
        let none = await model.answer("a1", action: allow, values: [:])
        XCTAssertNil(none)
        XCTAssertEqual(model.items.map(\.id), ["a2", "d1/s2/q1"])
        let address = await model.answer("a2", action: model.items[0].card.actions[1].id, values: [:])
        XCTAssertEqual(address?.host, "example.com")
        await model.answer("d1/s2/q1", action: model.items[0].card.actions[0].id, values: [:])
        XCTAssertEqual(model.items.map(\.id), [])
        XCTAssertEqual(log.all.count, 3)
        XCTAssertTrue(log.all[0].hasPrefix("/conversations/c1/approvals/a1"), log.all[0])
        XCTAssertTrue(log.all[2].contains(#""agentId":"s2""#), log.all[2])
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }
}
#endif
