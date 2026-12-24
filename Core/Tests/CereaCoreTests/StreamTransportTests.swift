#if os(macOS) || os(Linux)
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

final class StreamTransportTests: XCTestCase {
    /// A cancel can land at any point of `open`; none may leave the caller waiting. The server here
    /// never answers, so only the cancel ends a call.
    func testNoCancelLeavesACallerWaiting() async throws {
        let watchdog = Watchdog(name)
        defer { watchdog.stop() }
        let (fd, port) = try LoopbackSocket.open()
        defer { close(fd) }
        XCTAssertEqual(listen(fd, 8), 0)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        let transport = StreamTransport()
        defer { transport.invalidate() }
        for i in 0..<8000 {
            let started = DispatchSemaphore(value: 0)
            let opening = Task.detached {
                started.signal()
                _ = try await transport.open(request)
            }
            // A thread of its own waits and then cancels, a little later each time round.
            await withCheckedContinuation { (cancelled: CheckedContinuation<Void, Never>) in
                Thread.detachNewThread {
                    started.wait()
                    var spin = 0
                    for _ in 0..<((i % 200) * 20) { spin &+= Int.random(in: 0...1) }
                    if spin >= 0 { opening.cancel() }
                    cancelled.resume()
                }
            }
            _ = await opening.result
        }
    }

    /// The case the races rarely hit, made to happen: cancelled, and the task's end already told,
    /// before the flight is in.
    func testACancelWhoseEndCameBeforeTheFlightIsStillHeard() async throws {
        let watchdog = Watchdog(name, seconds: 20)
        defer { watchdog.stop() }
        let (fd, port) = try LoopbackSocket.open()
        defer { close(fd) }
        XCTAssertEqual(listen(fd, 8), 0)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        let transport = StreamTransport()
        defer { transport.invalidate() }
        let ended = DispatchSemaphore(value: 0)
        let (stream, startSignal) = AsyncStream<Void>.makeStream()
        let opening = Task.detached {
            for await _ in stream { break }
            _ = try await transport.open(request)
        }
        transport.taskEnded = { ended.signal() }
        transport.beforeFlight = {
            opening.cancel()
            XCTAssertEqual(ended.wait(timeout: .now() + 10), .success)
        }
        startSignal.yield()
        startSignal.finish()
        do {
            try await opening.value
            XCTFail("it was cancelled")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    func testAHugeWaitDoesNotTrap() async {
        for seconds in [1e300, .infinity, .nan, -1] {
            let sleeping = Task { try await Pacing.real.sleep(seconds) }
            sleeping.cancel()
            _ = await sleeping.result
        }
    }
}
#endif
