#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// Answers routes from a table and keeps what was asked, for the models of the code screens.
final class Scripted: @unchecked Sendable {
    struct Call { var route: String; var query: [String: String]; var body: [String: Any] }
    private let lock = NSLock()
    private var log: [Call] = []
    private var answers: [String: [FakeCerea.Reply]] = [:]

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// The answers of a route, in order; the last one stays.
    func on(_ route: String, _ replies: FakeCerea.Reply...) { locked { answers[route] = replies } }
    func on(_ route: String, json: Any, status: Int = 200) {
        on(route, .json(String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self), status: status))
    }
    static func problem(_ status: Int, _ code: String, details: [String: Any] = [:]) -> FakeCerea.Reply {
        let body: [String: Any] = ["status": status, "code": code, "detail": "", "details": details]
        return .json(String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self), status: status)
    }
    static func json(_ value: Any) -> FakeCerea.Reply {
        .json(String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self))
    }
    static let done = FakeCerea.Reply(status: 204)

    func calls(_ route: String) -> [Call] { locked { log.filter { $0.route == route } } }
    var routes: [String] { locked { log.map(\.route) } }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        let route = "\(r.method) \(r.route)"
        let body = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] ?? [:]
        return locked {
            log.append(Call(route: route, query: r.query, body: body))
            guard var queue = answers[route], let next = queue.first else { return nil }
            if queue.count > 1 { queue.removeFirst(); answers[route] = queue }
            return next
        }
    }
}

@MainActor
class CodeModelCase: APITestCase {
    let server = Scripted()
    var context: PageContext!

    override func setUp() async throws {
        try await super.setUp()
        routes { [server] in server.handle($0) }
        context = PageContext(client: client, engine: nil)
        context.revision = 2
    }

    func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async {
        for _ in 0..<1000 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("never came: \(what)", file: file, line: line)
    }
}
#endif
