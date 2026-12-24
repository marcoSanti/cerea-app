// The one-shot listener on 127.0.0.1 that the browser is sent back to. macOS and Linux only: an iOS
// app would use a private scheme (`SignInReturn(url:redirectURI:)`).
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public final class LoopbackReturn: Redacted, @unchecked Sendable {
    public static let path = "/callback"
    /// Large, as the browser sends every cookie of 127.0.0.1, whichever port set it.
    static let requestBytes = 65536
    private static let clients = 16

    public let redirectURI: String

    private let requestTimeout: TimeInterval
    private let prepare: @Sendable (Int32) -> Bool
    private let lock = NSLock()
    private var outcome: Result<SignInReturn, SignInError>?
    private var waiter: CheckedContinuation<SignInReturn, Error>?
    private var state: String?
    private var serving = 0
    private var fd: Int32

    /// Listens at once, on a random port. Nothing is accepted until `expect` gives the state. It
    /// ends by itself after `timeout`.
    public convenience init(timeout: TimeInterval = 300, requestTimeout: TimeInterval = 5) throws {
        try self.init(timeout: timeout, requestTimeout: requestTimeout, prepare: { LoopbackSocket.withoutSIGPIPE($0) })
    }

    init(timeout: TimeInterval, requestTimeout: TimeInterval, prepare: @escaping @Sendable (Int32) -> Bool) throws {
        self.prepare = prepare
        let (socket, port) = try LoopbackSocket.open()
        guard listen(socket, 16) == 0 else {
            close(socket)
            throw SignInError.unavailable(retryAfter: nil)
        }
        fd = socket
        redirectURI = "http://127.0.0.1:\(port)\(Self.path)"
        self.requestTimeout = requestTimeout
        let deadline = Date().addingTimeInterval(timeout)
        Thread { self.accepting(socket, until: deadline) }.start()
    }

    /// Only a request with this state ends the wait.
    public func expect(state: String) {
        lock.lock(); self.state = state; lock.unlock()
    }

    public func cancel() { finish(.failure(.cancelled)) }

    /// The browser's answer. Throws `timedOut` or `cancelled`; cancelling the task cancels too.
    /// One caller only.
    public func result() async throws -> SignInReturn {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SignInReturn, Error>) in
                lock.lock()
                if let outcome {
                    lock.unlock()
                    continuation.resume(with: outcome.mapError { $0 })
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            cancel()
        }
    }

    private var over: Bool { lock.lock(); defer { lock.unlock() }; return outcome != nil }

    private func finish(_ result: Result<SignInReturn, SignInError>) {
        lock.lock()
        if outcome != nil { lock.unlock(); return }
        outcome = result
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(with: result.mapError { $0 })
    }

    private func accepting(_ socket: Int32, until deadline: Date) {
        while !over {
            if Date() >= deadline { finish(.failure(.timedOut)); break }
            guard LoopbackSocket.readable(socket) else { continue }
            let client = accept(socket, nil, nil)
            if client < 0 { continue }
            // At once, while the peer is still there.
            guard prepare(client) else { close(client); continue }
            lock.lock()
            let room = serving < Self.clients
            if room { serving += 1 }
            lock.unlock()
            // Each on its own thread, so a silent connection does not hold up the browser's.
            guard room else { close(client); continue }
            Thread {
                self.serve(client)
                close(client)
                self.lock.lock(); self.serving -= 1; self.lock.unlock()
            }.start()
        }
        close(socket)
    }

    /// The request line, once the head is complete; nil when it is too big, too slow or cut off.
    private func requestLine(_ client: Int32) -> Substring? {
        let deadline = Date().addingTimeInterval(requestTimeout)
        var head = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while head.range(of: Data("\r\n\r\n".utf8)) == nil {
            if Date() >= deadline || head.count >= Self.requestBytes || over { return nil }
            guard LoopbackSocket.readable(client) else { continue }
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { return nil }
            head.append(contentsOf: buffer[0..<n])
        }
        if head.count > Self.requestBytes { return nil }
        return String(decoding: head, as: UTF8.self).split(separator: "\r\n").first
    }

    private func serve(_ client: Int32) {
        guard let line = requestLine(client) else { return }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[2].hasPrefix("HTTP/1.") else {
            return answer(client, "400 Bad Request", "This is not a sign-in answer.")
        }
        let target = parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard target[0] == Self.path else { return answer(client, "404 Not Found", "Nothing here.") }
        lock.lock(); let expected = state; lock.unlock()
        guard target.count == 2, let returned = SignInReturn(query: String(target[1])),
              let expected, returned.values["state"] == expected else {
            return answer(client, "400 Bad Request", "This is not the answer to the sign-in under way.")
        }
        // Answered first, so the page is there before the app closes anything.
        answer(client, "200 OK", "You can close this window and return to the app.")
        finish(.success(returned))
    }

    /// A fixed page: nothing of the request is ever shown.
    private func answer(_ client: Int32, _ status: String, _ text: String) {
        let body = "<!doctype html><meta charset=\"utf-8\"><title>Cerea</title><p>\(text)</p>"
        LoopbackSocket.write(client, "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n"
            + "Content-Security-Policy: default-src 'none'\r\nConnection: close\r\n\r\n\(body)")
    }
}
#endif
