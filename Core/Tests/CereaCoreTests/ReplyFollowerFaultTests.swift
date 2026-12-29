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

/// What goes wrong under a `ReplyFollower`.
final class ReplyFollowerFaultTests: APITestCase {
    private func follower(_ time: TestPacing, _ id: String = "m1", number: Int = 0) -> ReplyFollower {
        let message = Message(id: id, role: .assistant, status: .running, eventNumber: number)
        return ReplyFollower(client: client, conversationID: "c1", message: message, pacing: time.pacing)
    }

    private func all(_ follower: ReplyFollower) async -> [ReplySnapshot] {
        var out: [ReplySnapshot] = []
        for await state in follower.states() { out.append(state) }
        return out
    }

    private func texts(_ state: ReplySnapshot?) -> [String] { state?.parts.map(\.text) ?? [] }

    // MARK: Waiting and backing off

    func testRetryAfterZeroStillBacksOff() async throws {
        let connections = Counter()
        routes { _ in
            connections.next() < 4 ? .json("{}", status: 429, headers: ["Retry-After: 0"])
                : eventStream { $0.write(ending()) }
        }
        let time = TestPacing()
        _ = await all(follower(time))
        XCTAssertEqual(time.slept.count, 3)
        for (nap, least) in zip(time.slept, [0.49, 0.99, 1.99]) { XCTAssertGreaterThan(nap, least) }
    }

    func testTheServersWaitIsCappedAtAnHour() async throws {
        let connections = Counter()
        routes { _ in
            connections.next() == 1 ? .json("{}", status: 503, headers: ["Retry-After: 999999999"])
                : eventStream { $0.write(ending()) }
        }
        let time = TestPacing(holds: { $0 > 40 && $0 < 100 })
        _ = await all(follower(time))
        XCTAssertEqual(time.slept, [3600])
    }

    func testProgressStartsTheBackoffOver() async throws {
        let connections = Counter()
        // Lost only once the app has the part: a loss right behind it can take it along.
        let seen = DispatchSemaphore(value: 0)
        routes { _ in
            switch connections.next() {
            case 1, 2, 3: return .json("{}", status: 503)
            case 4: return brokenStream(partStart(1), after: { _ = seen.wait(timeout: .now() + 20) })
            default: return eventStream { $0.write(ending()) }
            }
        }
        let time = TestPacing()
        for await state in follower(time).states() where !state.parts.isEmpty { seen.signal() }
        XCTAssertEqual(time.slept.count, 4)
        XCTAssertLessThan(time.slept.last ?? 100, 0.6)
    }

    // MARK: The sign-in

    func testATokenFileThatCannotBeReadIsTriedAgain() async throws {
        routes { _ in eventStream { $0.write(partStart(1) + ending()) } }
        try breakTokenFile()
        let time = TestPacing(holds: { $0 < 1 || $0 > 40 })
        let follower = follower(time)
        async let states = all(follower)
        await time.waitForSleeper { $0 < 1 }
        try mendTokenFile()
        time.advance(1)
        let last = await states.last
        XCTAssertEqual(last?.phase, .finished(Open(.done)))
    }

    func testReadingAgainWithATokenFileThatCannotBeReadIsTriedAgain() async throws {
        let connections = Counter()
        routes { [self] r in
            if r.route.hasSuffix("/messages") {
                return .json(object(["items": [["id": "m1", "role": "assistant", "status": "done"]]]))
            }
            // Broken just before the message has to be read again.
            if connections.next() == 1 { try? breakTokenFile() }
            return eventStream { $0.write(frame("events_expired", "{}")) }
        }
        let time = TestPacing(holds: { $0 < 1 || $0 > 40 })
        let follower = follower(time)
        async let states = all(follower)
        await time.waitForSleeper { $0 < 1 }
        try mendTokenFile()
        time.advance(1)
        let last = await states.last
        XCTAssertEqual(last?.phase, .finished(Open(.done)))
    }

    func testASecondRefusedTokenGivesUp() async throws {
        let connections = Counter()
        routes { _ in
            // Ends after a few, so that a follower that goes on fails the test and does not hang it.
            connections.next() < 5 ? .json(#"{"code":"invalid_token"}"#, status: 401)
                : eventStream { $0.write(ending()) }
        }
        let states = await all(follower(TestPacing()))
        guard case .failed(let failure) = states.last?.phase else { return XCTFail() }
        XCTAssertEqual(failure.api?.status, 401)
        XCTAssertEqual(connections.value, 2)
    }

    // MARK: Redirects and hosts

    func testARedirectIsNotFollowedAndTheTokenGoesNowhereElse() async throws {
        let (fd, port) = try LoopbackSocket.open()
        defer { close(fd) }
        XCTAssertEqual(listen(fd, 8), 0)
        let connections = Counter()
        for target in ["http://127.0.0.1:\(port)/steal", "/chat/api/v3/elsewhere"] {
            let before = connections.value
            routes { r in
                if r.route == "/elsewhere" { return eventStream { $0.write(ending()) } }
                // As above: it ends if the 3xx is tried again and again.
                return connections.next() - before < 4 ? .init(status: 307, headers: ["Location: \(target)"])
                    : eventStream { $0.write(ending()) }
            }
            // A redirect that were followed would find nobody answering on the other port.
            let states = await all(follower(TestPacing()))
            XCTAssertEqual(states.last?.phase, .failed(FollowFailure(SignInError.serverRedirected)), target)
            XCTAssertEqual(connections.value - before, 1, target)
            XCTAssertFalse(LoopbackSocket.readable(fd), "something connected to the other host")
        }
        XCTAssertTrue(fake.requests("/elsewhere").isEmpty)
    }

    func testTheTokenIsOnlyPutOnRequestsToTheOwnServer() async throws {
        for address in ["http://127.0.0.1:1/chat/api/v3/events", "http://example.invalid/chat",
                        "http://user@127.0.0.1:\(fake.port)/chat"] {
            do {
                let made = try await session.authorised(URLRequest(url: URL(string: address)!))
                XCTFail("\(address) got \(made.request.value(forHTTPHeaderField: "Authorization") != nil)")
            } catch { XCTAssertEqual(error as? SignInError, .unsafeAddress, address) }
        }
    }

    // MARK: Silence and clocks

    func testHeartbeatsKeepAStreamAlive() async throws {
        let beat = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        let connections = Counter()
        routes { _ in
            _ = connections.next()
            return eventStream { out in
                out.write(partStart(1) + delta("a", 2))
                beat.wait()
                out.write(": heartbeat\n\n")
                finish.wait()
                out.write(ending())
            }
        }
        let time = TestPacing(holds: { $0 > 1 })
        var last: ReplySnapshot?
        var beaten = false
        for await state in follower(time).states() {
            last = state
            if beaten || texts(state) != ["a"] { continue }
            beaten = true
            await time.waitForSleeper { $0 > 40 }
            time.advance(30)
            let reads = time.uptimeReads
            beat.signal()
            // Until the chunk is heard. Bounded, so that a follower that does not listen fails here.
            for _ in 0..<2000 where time.uptimeReads == reads { try await Task.sleep(nanoseconds: 2_000_000) }
            XCTAssertGreaterThan(time.uptimeReads, reads, "the heartbeat was not heard")
            // 60 s after the first text, 30 after the heartbeat: 15 more to wait.
            time.advance(30)
            if time.uptimeReads > reads { await time.waitForSleeper { $0 > 14 && $0 < 16 } }
            finish.signal()
        }
        XCTAssertEqual(last?.phase, .finished(Open(.done)))
        XCTAssertEqual(connections.value, 1)
    }

    func testAWallClockSetBackDoesNotHideSilence() async throws {
        let connections = Counter()
        routes { _ in
            if connections.next() == 1 {
                return eventStream { out in
                    out.write(partStart(1) + delta("a", 2))
                    out.waitForHangUp()
                }
            }
            return eventStream { $0.write(ending()) }
        }
        let time = TestPacing()
        var last: ReplySnapshot?
        var done = false
        for await state in follower(time).states() {
            last = state
            if done || texts(state) != ["a"] { continue }
            done = true
            await time.waitForSleeper { $0 > 40 }
            time.setClockBack(3600)
            time.advance(46)
        }
        XCTAssertEqual(last?.phase, .finished(Open(.done)))
        XCTAssertEqual(connections.value, 2)
    }

    func testAClockSetBackDoesNotFreezeTheText() async throws {
        let more = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        routes { _ in
            eventStream { out in
                out.write(partStart(1) + delta("a", 2))
                more.wait()
                out.write(delta("b", 3))
                finish.wait()
                out.write(ending())
            }
        }
        let time = TestPacing(holds: { $0 < 0.04 || $0 > 40 })
        var last: ReplySnapshot?
        var back = false
        for await state in follower(time).states() {
            last = state
            if !back, texts(state) == ["a"] {
                back = true
                time.advance(-3600)
                more.signal()
                let asked = Box<TimeInterval>()
                await time.waitForSleeper { seconds in
                    // Not the silence watch, which sleeps 45 s.
                    guard seconds < 0.04 || seconds > 1000 else { return false }
                    asked.add(seconds)
                    return true
                }
                XCTAssertLessThan(asked.all.first ?? 100, 0.04)
                time.advance(1)
            } else if texts(state) == ["ab"], state.phase == .following {
                finish.signal()
            }
        }
        XCTAssertEqual(texts(last), ["ab"])
    }

    // MARK: Replays

    /// The final answer replaces the draft: the text shown does not go back while it arrives, though
    /// every event has the number of an earlier one.
    func testAReplacedDraftDoesNotBlink() async throws {
        let replace = DispatchSemaphore(value: 0)
        let connections = Counter()
        routes { _ in
            if connections.next() == 1 {
                let first = partStart(1) + delta("hello ", 2) + delta("world", 3)
                var reply = eventStream { out in
                    func chunk(_ text: String) { out.write("\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n") }
                    chunk(first)
                    replace.wait()
                    chunk(frame("partReset", #"{"from":0}"#) + partStart() + delta("Hel"))
                    // Lost before the number that completes it.
                    out.write("100\r\nhalf")
                }
                reply.headers.append("Transfer-Encoding: chunked")
                return reply
            }
            return eventStream { $0.write(frame("partReset", #"{"from":0}"#) + partStart() + delta("Hello, world.", 4) + ending()) }
        }
        let time = TestPacing(holds: { $0 == 0.5 || $0 > 40 })
        var seen: [ReplySnapshot] = []
        var replaced = false
        for await state in follower(time).states() {
            seen.append(state)
            if !replaced, texts(state) == ["hello world"] {
                replaced = true
                time.advance(1)
                replace.signal()
            }
        }
        XCTAssertEqual(texts(seen.last), ["Hello, world."])
        let lost = seen.filter { $0.phase == .reconnecting }
        XCTAssertFalse(lost.isEmpty)
        for state in lost { XCTAssertEqual(texts(state), ["hello world"]) }
    }

    func testAConnectionLostInTheMiddleOfAReplayNeverShowsLess() async throws {
        let next = DispatchSemaphore(value: 0)
        let connections = Counter()
        let reset = frame("partReset", #"{"from":0}"#)
        routes { _ in
            switch connections.next() {
            case 1: return brokenStream(partStart(1) + delta("hello world", 2), after: { next.wait() })
            case 2: return brokenStream(reset + partStart() + delta("hel"))
            // Closed in good order, but also in the middle.
            case 3: return eventStream { $0.write(reset + partStart() + delta("hello")) }
            default: return eventStream { $0.write(reset + partStart() + delta("hello world!", 3) + ending()) }
            }
        }
        let time = TestPacing(holds: { $0 == 0.5 || $0 > 40 })
        var seen: [String] = []
        var released = false
        for await state in follower(time).states() {
            if let text = state.parts.first?.text { seen.append(text) }
            if !released, state.parts.first?.text == "hello world" {
                released = true
                next.signal()
            }
        }
        XCTAssertEqual(connections.value, 4)
        XCTAssertEqual(seen.last, "hello world!")
        for (was, now) in zip(seen, seen.dropFirst()) { XCTAssertGreaterThanOrEqual(now.count, was.count, "\(seen)") }
    }

    /// A flush that waits would send what the cut replay holds by then.
    func testAReplayCutShortLeavesNoFlushWaiting() async throws {
        let more = DispatchSemaphore(value: 0)
        let connections = Counter()
        let reset = frame("partReset", #"{"from":0}"#)
        routes { _ in
            if connections.next() > 1 {
                return eventStream { $0.write(reset + partStart() + delta("hello world!", 4) + ending()) }
            }
            var reply = eventStream { out in
                func chunk(_ text: String) { out.write("\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n") }
                chunk(partStart(1) + delta("hello world", 2))
                more.wait()
                // More text, then a replay that the close cuts short.
                chunk(delta("!", 3) + reset + partStart() + delta("hel"))
                out.write("0\r\n\r\n")
            }
            reply.headers.append("Transfer-Encoding: chunked")
            return reply
        }
        // Flushes, the backoff and the replay hold wait for the test.
        let time = TestPacing(holds: { $0 <= 0.5 || $0 > 40 })
        let follower = follower(time)
        var driven = false
        var last: ReplySnapshot?
        for await state in follower.states() {
            last = state
            if driven || texts(state) != ["hello world"] { continue }
            driven = true
            more.signal()
            await time.waitForSleeper { $0 > 0.4 && $0 < 0.5 }
            let pending = await follower.flushIsPending
            XCTAssertFalse(pending)
            time.advance(1)
        }
        XCTAssertEqual(texts(last), ["hello world!"])
    }

    // MARK: Ending

    func testTheTransportIsInvalidatedWhenItEnds() async throws {
        routes { _ in eventStream { $0.write(ending()) } }
        let follower = follower(TestPacing())
        _ = await all(follower)
        let invalidated = await follower.transport?.isInvalidated
        XCTAssertEqual(invalidated, true)
    }

    // MARK: Places

    func testSevenStreamsAtMostAndTheLastAskedGoesFirst() async throws {
        let open = Box<String>()
        let close = DispatchSemaphore(value: 0)
        routes { r in
            let id = String(r.route.split(separator: "/")[3])
            open.add(id)
            return eventStream { out in
                out.write(partStart(1) + delta("a", 2))
                // The first one's connection ends when the test says, as the server ends one.
                if id == "m1", open.all.filter({ $0 == "m1" }).count == 1 { close.wait(); return }
                out.waitForHangUp()
            }
        }
        let time = TestPacing()
        var tasks: [String: Task<Void, Never>] = [:]
        var streams: [String: AsyncStream<ReplySnapshot>.Iterator] = [:]
        for n in 1...9 {
            var states = follower(time, "m\(n)").states().makeAsyncIterator()
            // Until it has text, or says it waits.
            while let state = await states.next(), texts(state) != ["a"], state.phase != .reconnecting {}
            streams["m\(n)"] = states
        }
        XCTAssertEqual(open.all.sorted(), (1...7).map { "m\($0)" })
        func text(_ id: String) async {
            var states = streams[id]!
            while let state = await states.next(), texts(state) != ["a"] || state.phase != .following {}
            streams[id] = states
        }
        // A place comes free by a cancel: the last asked for takes it.
        tasks["m2"] = Task { [states = streams.removeValue(forKey: "m2")!] in
            var states = states
            while await states.next() != nil {}
        }
        tasks["m2"]?.cancel()
        await text("m9")
        XCTAssertEqual(open.all.count, 8)
        XCTAssertEqual(open.all.last, "m9")
        // By a connection that ends: m8 was asked for after m1, so m1 gives way.
        close.signal()
        await text("m8")
        XCTAssertEqual(open.all.last, "m8")
        XCTAssertEqual(open.all.filter { $0 == "m1" }.count, 1)
        streams = [:]
    }

    /// A lost stream gives its place up while it backs off; a planned close does not.
    func testALostStreamGivesItsPlaceToOneThatWaits() async throws {
        let open = Box<String>()
        let lose = DispatchSemaphore(value: 0)
        routes { r in
            let id = String(r.route.split(separator: "/")[3])
            open.add(id)
            // The second is lost when the test says.
            if id == "m2" { return brokenStream(partStart(1) + delta("a", 2), after: { lose.wait() }) }
            return eventStream { out in
                out.write(partStart(1) + delta("a", 2))
                out.waitForHangUp()
            }
        }
        let time = TestPacing(holds: { $0 == 0.5 || $0 > 40 || ($0 > 0.4 && $0 < 0.5) })
        var streams: [AsyncStream<ReplySnapshot>.Iterator] = []
        var first = follower(time, "m1").states().makeAsyncIterator()
        while let state = await first.next(), texts(state) != ["a"] {}
        for n in 2...8 {
            var states = follower(time, "m\(n)").states().makeAsyncIterator()
            while let state = await states.next(), texts(state) != ["a"], state.phase != .reconnecting {}
            streams.append(states)
        }
        XCTAssertFalse(open.all.contains("m8"))
        lose.signal()
        var last = streams[6]
        while let state = await last.next(), texts(state) != ["a"] || state.phase != .following {}
        XCTAssertEqual(open.all.last, "m8")
        streams = []
    }
}
#endif
