#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The settings of a `FakeCerea`: what each change sends, held or refused when the test says.
final class FakeSettings: @unchecked Sendable {
    private let lock = NSLock()
    var held: [DispatchSemaphore] = []
    private var patches: [String] = []
    private var refusals = 0
    private var gate: DispatchSemaphore?
    private var arrived: (@Sendable () -> Void)?
    private var deletes = 0

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { patches } }
    var deleted: Int { locked { deletes } }
    func refuseNext(_ count: Int = 1) { locked { refusals = count } }

    /// The next change waits until the semaphore is signalled.
    func hold(_ told: @escaping @Sendable () -> Void) -> DispatchSemaphore {
        let made = DispatchSemaphore(value: 0)
        locked { gate = made; arrived = told }
        return made
    }

    private var readGate: DispatchSemaphore?
    private var readArrived: (@Sendable () -> Void)?

    /// The next read is answered, as things were, once the semaphore is signalled.
    func holdRead(_ told: @escaping @Sendable () -> Void) -> DispatchSemaphore {
        let made = DispatchSemaphore(value: 0)
        locked { readGate = made; readArrived = told }
        return made
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        switch (r.method, r.route) {
        case ("GET", "/settings"), ("GET", "settings"):
            let (gate, told) = locked { () -> (DispatchSemaphore?, (@Sendable () -> Void)?) in
                let out = (readGate, readArrived)
                readGate = nil; readArrived = nil
                return out
            }
            told?()
            gate?.wait()
            return .json(#"{"webSearchEnabled":true,"memoryEnabled":false,"instructions":"Be short","toolApprovalPolicy":"manual","notifications":{"chatTurn":false}}"#)
        case ("PATCH", "/settings"), ("PATCH", "settings"):
            let (gate, told, refused) = locked { () -> (DispatchSemaphore?, (@Sendable () -> Void)?, Bool) in
                patches.append(r.body)
                let out = (self.gate, arrived, refusals > 0)
                if refusals > 0 { refusals -= 1 }
                self.gate = nil; arrived = nil
                return out
            }
            told?()
            gate?.wait()
            if refused { return .json(#"{"code":"invalid_request","detail":"Not that."}"#, status: 400) }
            return FakeCerea.Reply(status: 204)
        case ("DELETE", "/conversations"), ("DELETE", "conversations"):
            locked { deletes += 1 }
            return FakeCerea.Reply(status: 204)
        case (_, "/document-readers"), (_, "document-readers"):
            return .json(#"{"items":[{"id":"reader/one","isDefault":true}]}"#)
        default: return nil
        }
    }
}

@MainActor
final class SettingsStoreTests: APITestCase {
    private var server = FakeSettings()
    private var store: SettingsStore!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeSettings()
        routes { [server] in server.handle($0) }
        store = SettingsStore(PageContext(client: client, engine: nil))
        await store.load()
    }

    private func settled() async {
        while store.saving { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    /// A read that was on its way while a choice was saved does not take it back.
    func testASlowReadDoesNotUndoASavedChoice() async throws {
        var gate: DispatchSemaphore!
        var loading: Task<Void, Never>!
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            gate = server.holdRead { arrived.resume() }
            loading = Task { await store.load() }
        }
        store.change(.webSearch(false))
        await settled()
        gate.signal()
        await loading.value
        XCTAssertEqual(store.settings?.webSearchEnabled, false)
    }

    func testLoadAndOptimisticChange() async throws {
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertEqual(store.documentReaders.map(\.id), ["reader/one"])
        store.change(.webSearch(false))
        XCTAssertEqual(store.settings?.webSearchEnabled, false)
        await settled()
        XCTAssertEqual(store.settings?.webSearchEnabled, false)
        XCTAssertEqual(server.sent, [#"{"webSearchEnabled":false}"#])
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testARefusedChangeGoesBackAndSaysWhy() async throws {
        server.refuseNext()
        store.change(.memory(true))
        XCTAssertEqual(store.settings?.memoryEnabled, true)
        await settled()
        XCTAssertEqual(store.settings?.memoryEnabled, false)
        XCTAssertEqual(store.failures["memory"], .server("Not that."))
        // Trying again takes the words away.
        store.change(.memory(true))
        XCTAssertNil(store.failures["memory"])
        await settled()
        XCTAssertEqual(store.settings?.memoryEnabled, true)
    }

    func testOneRequestAtATimeForAFieldAndTheNewestWins() async throws {
        let arrived = expectation(description: "the first change arrives")
        let gate = server.hold { arrived.fulfill() }
        store.change(.toolApproval(.alwaysAllow))
        await fulfillment(of: [arrived], timeout: 10)
        store.change(.toolApproval(.manual))
        store.change(.toolApproval(.alwaysAllow))
        store.change(.toolApproval(.manual))
        XCTAssertEqual(store.settings?.toolApprovalPolicy?.known, .manual)
        XCTAssertEqual(server.sent.count, 1)
        gate.signal()
        await settled()
        XCTAssertEqual(server.sent, [#"{"toolApprovalPolicy":"always-allow"}"#, #"{"toolApprovalPolicy":"manual"}"#])
        XCTAssertEqual(store.settings?.toolApprovalPolicy?.known, .manual)
    }

    func testEachNotificationAndModelIsItsOwnField() async throws {
        store.change(.notification(.chatTurn, true))
        store.change(.override(.tools, model: "a/b", false))
        await settled()
        XCTAssertEqual(store.settings?.notifications?.chatTurn, true)
        XCTAssertEqual(store.settings?.toolOverrides, ["a/b": false])
        XCTAssertEqual(Set(server.sent), [#"{"notifications":{"chatTurn":true}}"#, #"{"toolOverrides":{"a\/b":false}}"#])
    }

    func testDeletingEveryChat() async throws {
        let outcome = await store.deleteAllChats()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(server.deleted, 1)
    }
}
#endif
