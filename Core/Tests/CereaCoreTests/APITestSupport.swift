#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Time the test moves. A sleep shorter than `holdFrom` passes at once (the clock moves on); a
/// longer one, or a held one, waits until the test advances the clock.
final class TestPacing: @unchecked Sendable {
    private struct Sleeper {
        var id: Int
        var until: Date
        var seconds: TimeInterval
        var wake: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 2_000_000)
    /// How far the wall clock has been set back; `uptime` does not see it.
    private var back: TimeInterval = 0
    private var reads = 0
    private var sleepers: [Sleeper] = []
    private var counter = 0
    private var cancelled: Set<Int> = []
    private var naps: [TimeInterval] = []
    private var watchers: [(match: @Sendable (TimeInterval) -> Bool, wake: CheckedContinuation<Void, Never>)] = []
    private let holds: @Sendable (TimeInterval) -> Bool

    /// By default only the silence watchdog (45 s) waits.
    init(holds: @escaping @Sendable (TimeInterval) -> Bool = { $0 > 40 }) { self.holds = holds }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var now: Date { locked { time - back } }
    /// How often the time that only goes forward was read.
    var uptimeReads: Int { locked { reads } }
    func setClockBack(_ seconds: TimeInterval) { locked { back += seconds } }
    /// The sleeps that passed at once.
    var slept: [TimeInterval] { locked { naps } }

    var pacing: Pacing {
        Pacing(now: { self.now }, sleep: { try await self.sleep($0) }, random: { 0.999 },
               uptime: { self.locked { self.reads += 1; return self.time.timeIntervalSinceReferenceDate } })
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        if !holds(seconds) {
            locked { naps.append(seconds); time += seconds }
            await Task.yield()
            return
        }
        let id = locked { counter += 1; return counter }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled.remove(id) != nil {
                    lock.unlock()
                    return wake.resume(throwing: CancellationError())
                }
                sleepers.append(Sleeper(id: id, until: time + seconds, seconds: seconds, wake: wake))
                let told = watchers.filter { $0.match(seconds) }
                watchers.removeAll { $0.match(seconds) }
                lock.unlock()
                told.forEach { $0.wake.resume() }
            }
        } onCancel: {
            lock.lock()
            guard let i = sleepers.firstIndex(where: { $0.id == id }) else {
                cancelled.insert(id)
                return lock.unlock()
            }
            let sleeper = sleepers.remove(at: i)
            lock.unlock()
            sleeper.wake.resume(throwing: CancellationError())
        }
    }

    /// Returns once something that matches is asleep.
    func waitForSleeper(_ match: @escaping @Sendable (TimeInterval) -> Bool) async {
        await withCheckedContinuation { wake in
            lock.lock()
            if sleepers.contains(where: { match($0.seconds) }) {
                lock.unlock()
                return wake.resume()
            }
            watchers.append((match, wake))
            lock.unlock()
        }
    }

    func advance(_ seconds: TimeInterval) {
        let due: [Sleeper] = locked {
            time += seconds
            let due = sleepers.filter { $0.until <= time }
            sleepers.removeAll { $0.until <= time }
            return due
        }
        due.forEach { $0.wake.resume() }
    }
}

/// A signed-in client of a `FakeCerea`.
class APITestCase: XCTestCase {
    var dir = ""
    var clock = TestClock()
    var fake: FakeCerea!
    var session: SignInSession!
    var client: CereaClient!
    private var watchdog: Watchdog?

    override func setUp() async throws {
        watchdog = Watchdog(name)
        dir = NSTemporaryDirectory() + "cereaapi-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        clock = TestClock()
        fake = try FakeCerea(clock: clock)
        let clock = clock
        session = try SignInSession(server: fake.address, store: TokenStore(directory: dir + "/sign-in"),
                                    now: { clock.now }, sleep: { clock.sleep($0) })
        let redirect = "org.cerea.app:/callback"
        let attempt = try await session.start(appName: "Cerea", deviceName: "Laptop", redirectURI: redirect)
        let answer = try XCTUnwrap(SignInReturn(query: XCTUnwrap(fake.consent(attempt.url))))
        try await session.finish(attempt, answer)
        client = CereaClient(session: session)
    }

    override func tearDown() async throws {
        watchdog?.stop()
        fake.stop()
        try? FileManager.default.removeItem(atPath: dir)
    }

    func routes(_ handler: @escaping @Sendable (FakeCerea.Request) -> FakeCerea.Reply?) {
        fake.set { $0.routes = handler }
    }
}

/// An event stream answer that `body` writes.
func eventStream(_ body: @escaping @Sendable (FakeStream) -> Void) -> FakeCerea.Reply {
    var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
    reply.stream = body
    return reply
}

/// The same, chunked, and gone before the last chunk: a connection lost in the middle.
func brokenStream(_ text: String, after: @escaping @Sendable () -> Void = {}) -> FakeCerea.Reply {
    var reply = eventStream { out in
        out.write("\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n")
        after()
        out.write("100\r\nhalf")
    }
    reply.headers.append("Transfer-Encoding: chunked")
    return reply
}

/// One event of a reply's stream.
func frame(_ event: String, _ data: String, id: Int? = nil) -> String {
    (id.map { "id: \($0)\n" } ?? "") + "event: \(event)\ndata: \(data)\n\n"
}

func partStart(_ id: Int? = nil) -> String { frame("partStart", #"{"index":0,"part":{"type":"text","id":"p0"}}"#, id: id) }
func delta(_ text: String, _ id: Int? = nil) -> String { frame("partDelta", #"{"id":"p0","text":"\#(text)"}"#, id: id) }
func ending(_ status: String = "done") -> String { frame("end", #"{"status":"\#(status)"}"#) }

extension APITestCase {
    var tokenFile: String { dir + "/sign-in/tokens.json" }

    /// Makes the token file one that is not opened (`SignInError.storage`), and back.
    func breakTokenFile() throws {
        try FileManager.default.moveItem(atPath: tokenFile, toPath: tokenFile + ".held")
        try FileManager.default.createSymbolicLink(atPath: tokenFile, withDestinationPath: tokenFile + ".held")
    }
    func mendTokenFile() throws {
        try FileManager.default.removeItem(atPath: tokenFile)
        try FileManager.default.moveItem(atPath: tokenFile + ".held", toPath: tokenFile)
    }
}

/// Counts up, from any thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

/// Keeps what is put into it, from any thread.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
    func add(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
}

extension FakeCerea.Request {
    var route: String { String(path.split(separator: "?").first ?? "").replacingOccurrences(of: "/chat/api/v3", with: "") }
    var query: [String: String] {
        path.split(separator: "?", maxSplits: 1).count > 1
            ? FormEncoding.decode(String(path.split(separator: "?", maxSplits: 1)[1])) ?? [:] : [:]
    }
}

func object(_ value: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
}
#endif
