#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// A socket the test speaks through.
private final class FakeSocket: TerminalSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [TerminalMessage] = []
    private let stream: AsyncThrowingStream<TerminalMessage, Error>
    private let continuation: AsyncThrowingStream<TerminalMessage, Error>.Continuation
    private var iterator: AsyncThrowingStream<TerminalMessage, Error>.Iterator
    private(set) var closed = false

    init() {
        (stream, continuation) = AsyncThrowingStream.makeStream()
        iterator = stream.makeAsyncIterator()
    }

    func send(_ message: TerminalMessage) async throws { lock.lock(); sent.append(message); lock.unlock() }
    func receive() async throws -> TerminalMessage {
        guard let next = try await iterator.next() else { throw TerminalClosed() }
        return next
    }
    func close() { closed = true; continuation.finish() }

    func output(_ offset: UInt64, _ text: String) {
        var data = TerminalFrame.make(kind: 1, offset: offset, payload: Array(text.utf8))
        data[data.startIndex] = 1
        continuation.yield(.bytes(data))
    }
    func say(_ text: String) { continuation.yield(.text(text)) }
    func end(_ closed: TerminalClosed) { continuation.finish(throwing: closed) }

    private var frames: [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        return sent.compactMap { if case .bytes(let data) = $0 { [UInt8](data) } else { nil } }
    }
    var typed: String { String(decoding: frames.filter { $0[0] == 2 }.flatMap { $0.dropFirst(11) }, as: UTF8.self) }
    var acks: [UInt64] { frames.filter { $0[0] == 3 }.map { $0[3..<11].reduce(0) { $0 << 8 | UInt64($1) } } }
    var texts: [String] {
        lock.lock(); defer { lock.unlock() }
        return sent.compactMap { if case .text(let text) = $0 { text } else { nil } }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 100.0
    var now: Double { lock.lock(); defer { lock.unlock() }; return time }
    func advance(_ by: Double) { lock.lock(); time += by; lock.unlock() }
}

private final class FakeDialer: TerminalDialer, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeSocket] = []
    private var urls: [URL] = []
    func open(_ url: URL) async -> any TerminalSocket {
        let socket = FakeSocket()
        lock.lock(); made.append(socket); urls.append(url); lock.unlock()
        return socket
    }
    var sockets: [FakeSocket] { lock.lock(); defer { lock.unlock() }; return made }
    var addresses: [String] { lock.lock(); defer { lock.unlock() }; return urls.map(\.absoluteString) }
}

@MainActor
final class TerminalConnectionTests: CodeModelCase {
    private let dialer = FakeDialer()

    private let ticks = Clock()

    private func connected() async -> (TerminalConnection, FakeSocket) {
        server.on("POST /terminals/ticket", json: ["ticket": "t1", "expiresAt": "x"])
        let connection = TerminalConnection(context, computer: "pc", terminal: "1", columns: 20, rows: 4,
                                            dialer: dialer, pause: { _ in await Task.yield() }, now: { [ticks] in ticks.now })
        connection.connect()
        await wait("a socket") { dialer.sockets.count == 1 }
        return (connection, dialer.sockets[0])
    }

    private func row(_ connection: TerminalConnection, _ index: Int = 0) -> String {
        connection.screen.text(from: (index, 0), to: (index, 19))
    }

    func testShowsOutputSendsInputAndAnswersTheCursorQuestion() async {
        let (connection, socket) = await connected()
        socket.output(0, "hi\u{1b}[6n")
        await wait("output") { row(connection) == "hi" }
        XCTAssertEqual(connection.state, .live)
        connection.type(Array("ls\r".utf8))
        await wait("input") { socket.typed.hasSuffix("ls\r") }
        XCTAssertEqual(socket.typed, "\u{1b}[1;3Rls\r")
        connection.resize(columns: 30, rows: 5)
        await wait("size") { socket.texts.last?.contains("\"cols\":30") == true }
        XCTAssertTrue(socket.texts.last!.contains("\"claim\":true"))
        connection.close()
        XCTAssertTrue(socket.closed)
    }

    func testAcknowledgesEvery64KiB() async {
        let (connection, socket) = await connected()
        let chunk = String(repeating: "x", count: 30_000)
        socket.output(100, chunk)
        socket.output(30_100, chunk)
        socket.output(60_100, chunk)
        await wait("an ack") { !socket.acks.isEmpty }
        XCTAssertEqual(socket.acks, [90_100])
        connection.close()
    }

    func testReconnectsFromTheNextByteAndWritesNothingTwice() async {
        let (connection, socket) = await connected()
        socket.output(0, "abc")
        await wait("output") { row(connection) == "abc" }
        socket.end(TerminalClosed(code: 4408, reason: "reconnect"))
        await wait("again") { dialer.sockets.count == 2 }
        XCTAssertTrue(dialer.addresses[1].contains("from=3"), dialer.addresses[1])
        XCTAssertTrue(dialer.addresses[1].hasPrefix("ws"))
        let second = dialer.sockets[1]
        second.output(1, "bcde")
        await wait("the rest") { row(connection) == "abcde" }
        XCTAssertFalse(connection.gap)
        second.output(9, "z")
        await wait("a gap") { connection.gap }
        second.say(#"{"t":"reset","prelude":"\#(Data("\u{1b}[?2004h".utf8).base64EncodedString())"}"#)
        await wait("reset") { connection.screen.bracketedPaste }
        XCTAssertEqual(row(connection), "")
        second.say(#"{"t":"exit","code":3}"#)
        await wait("exit") { connection.state == .exited(3) }
        connection.connect()
        XCTAssertEqual(connection.state, .exited(3))
    }

    func testOfflineAndEndedSignIn() async {
        let (connection, socket) = await connected()
        socket.say(#"{"t":"machine-offline"}"#)
        await wait("offline") { connection.state == .computerOffline }
        connection.type(Array("x".utf8))
        socket.say(#"{"t":"machine-online"}"#)
        await wait("back") { connection.state == .live }
        XCTAssertEqual(socket.typed, "")
        socket.end(TerminalClosed(code: 4403, reason: "reauth_required"))
        await wait("sign in") { connection.state == .failed(.signIn) }
        XCTAssertEqual(dialer.sockets.count, 1)
    }

    func testARefusedConnectionForTooManyStops() async {
        let (connection, socket) = await connected()
        socket.end(TerminalClosed(status: 429))
        await wait("limit") { connection.state == .failed(.limit) }
    }

    func testAnIdleShellIsLiveOnceTheSocketIsOpen() async {
        let (connection, socket) = await connected()
        await wait("live") { connection.state == .live }
        XCTAssertTrue(socket.texts.first?.contains("\"claim\":true") == true)
        connection.close()
    }

    func testOldQuestionsInAReplayAreNotAnswered() async {
        let (connection, socket) = await connected()
        socket.say(#"{"t":"reset"}"#)
        await wait("live") { connection.state == .live }
        // The replay may take a while to start: the quiet is counted from its first output.
        ticks.advance(10)
        socket.output(0, "a\u{1b}[6n\u{1b}[c")
        ticks.advance(1.5)
        socket.output(8, "b\u{1b}[c")
        await wait("the replay") { row(connection) == "ab" }
        connection.type(Array("x".utf8))
        await wait("input") { socket.typed == "x" }
        socket.output(12, "\u{1b}[5n")
        await wait("an answer") { socket.typed == "x\u{1b}[0n" }
        socket.say(#"{"t":"reset"}"#)
        socket.output(0, "c\u{1b}[5n")
        await wait("again") { row(connection) == "c" }
        ticks.advance(2.1)
        socket.output(5, "\u{1b}[5n")
        await wait("quiet") { socket.typed == "x\u{1b}[0n\u{1b}[0n" }
        connection.close()
    }

    func testATerminalJustMadeGetsAnswersInItsFirstReplayOnly() async {
        server.on("POST /terminals", json: ["id": "2", "name": "two", "state": "running"], status: 201)
        server.on("POST /terminals/ticket", json: ["ticket": "t1", "expiresAt": "x"])
        let model = TerminalsModel(context, computer: "pc", folder: "w", dialer: dialer)
        await model.open()
        let connection = model.connection("2")
        connection.connect()
        await wait("a socket") { dialer.sockets.count == 1 }
        let socket = dialer.sockets[0]
        socket.say(#"{"t":"reset"}"#)
        socket.output(0, "a\u{1b}[5n")
        await wait("an answer") { socket.typed == "\u{1b}[0n" }
        // Lost output, replayed: those were answered already.
        socket.say(#"{"t":"reset"}"#)
        socket.output(0, "b\u{1b}[5n")
        await wait("the replay") { row(connection) == "b" }
        XCTAssertEqual(socket.typed, "\u{1b}[0n")
        connection.close()
    }

    /// As in the app's pictures: there is no server to say where its API is.
    func testASampleContextReachesItsStandInTerminal() async throws {
        let sample = try XCTUnwrap(PageContext.sample(features: [:]) { _, path, _ in
            path == "terminals/ticket" ? (200, #"{"ticket":"sample"}"#) : (404, "")
        })
        let connection = TerminalConnection(sample, computer: "pc", terminal: "1", dialer: dialer)
        connection.connect()
        await wait("a socket") { dialer.sockets.count == 1 }
        await wait("live") { connection.state == .live }
        connection.close()
    }

    func testATerminalThatIsNotThereAnyMoreSaysSo() async {
        server.on("POST /terminals/ticket", Scripted.problem(404, "not_found"))
        let connection = TerminalConnection(context, computer: "pc", terminal: "1", dialer: dialer)
        connection.connect()
        await wait("gone") { connection.state == .gone }
        XCTAssertEqual(CodeProblem.of(APIError(status: 404, code: Open(.not_found), detail: "The terminal is not turned on here.")),
                       .server("The terminal is not turned on here."))
    }

    func testListOpenAndEnd() async {
        server.on("GET /terminals", json: ["items": [["id": "1", "name": "one", "state": "running"]], "nextCursor": NSNull()])
        server.on("POST /terminals", json: ["id": "2", "name": "two", "state": "running"], status: 201)
        server.on("DELETE /terminals", Scripted.done)
        let model = TerminalsModel(context, computer: "pc", folder: "w", dialer: dialer)
        await model.load()
        XCTAssertEqual(model.current, "1")
        await model.open(columns: 90, rows: 20)
        XCTAssertEqual(model.current, "2")
        XCTAssertEqual(server.calls("POST /terminals").last?.body["cols"] as? Int, 90)
        await model.end("2")
        XCTAssertEqual(model.terminals.map(\.id), ["1"])
        XCTAssertEqual(server.calls("DELETE /terminals").last?.query["terminalId"], "2")
    }
}
#endif
