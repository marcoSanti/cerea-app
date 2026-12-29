import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why one connection of an event stream ended.
enum ConnectionEnd: Sendable {
    /// The one reading it had enough.
    case done
    /// The server closed it, as it does every few minutes.
    case closed
    /// It broke in the middle.
    case broken
    /// Nothing came for too long, heartbeats included.
    case silent
    /// Could not connect, or the server said to wait.
    case unreachable(retryAfter: TimeInterval?, error: any Error)
    /// Trying again cannot help.
    case refused(any Error)
}

/// Opens one server-sent-events connection with the app's sign-in and hands over its events.
struct EventConnection: Sendable {
    /// Heartbeats come every 15 seconds at least.
    static let silence: TimeInterval = 45

    let client: CereaClient
    let transport: StreamTransport
    let pacing: Pacing

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var time: TimeInterval
        private var head = false
        init(_ time: TimeInterval) { self.time = time }
        var answered: Bool { lock.lock(); defer { lock.unlock() }; return head }
        func markHead() { lock.lock(); head = true; lock.unlock() }
        var last: TimeInterval { lock.lock(); defer { lock.unlock() }; return time }
        func mark(_ now: TimeInterval) { lock.lock(); time = now; lock.unlock() }
    }

    /// `handle` answers false to stop. `lastEventID` is sent as `Last-Event-ID`. `headers`: how
    /// long the answer's head may take; `silence` is counted from it.
    func run(_ call: CereaClient.Call, lastEventID: String?, silence: TimeInterval = EventConnection.silence,
             headers: TimeInterval? = nil,
             handle: @escaping @Sendable (ServerSentEvent) async -> Bool) async -> ConnectionEnd {
        let headers = headers ?? silence
        let heard = Heard(pacing.uptime())
        return await withTaskGroup(of: ConnectionEnd.self) { group in
            group.addTask {
                await read(call, lastEventID: lastEventID, heard: heard, handle: handle)
            }
            group.addTask {
                while !Task.isCancelled {
                    let limit = heard.answered ? silence : headers
                    // Clamped, should an injected clock go back.
                    let left = min(limit, heard.last + limit - pacing.uptime())
                    if left <= 0 { return .silent }
                    // Never past `silence`: the head may come meanwhile.
                    do { try await pacing.sleep(min(left, silence)) } catch { break }
                }
                return .closed
            }
            let first = await group.next() ?? .closed
            group.cancelAll()
            return first
        }
    }

    private func read(_ call: CereaClient.Call, lastEventID: String?, heard: Heard,
                      handle: @escaping @Sendable (ServerSentEvent) async -> Bool) async -> ConnectionEnd {
        var call = call
        call.headers["Accept"] = "text/event-stream"
        if let lastEventID { call.headers["Last-Event-ID"] = lastEventID }
        var refused: String?
        do {
            while true {
                let plain = try await client.request(call)
                let (request, token, signInID) = try await client.session.authorised(plain, refused: refused)
                let response: HTTPURLResponse, body: AsyncThrowingStream<Data, Error>
                do {
                    (response, body) = try await transport.open(request)
                } catch {
                    return .unreachable(retryAfter: nil, error: SignInError.unavailable(retryAfter: nil))
                }
                if response.statusCode == 200 {
                    heard.mark(pacing.uptime())
                    heard.markHead()
                    var reader = ServerSentEventReader()
                    do {
                        for try await chunk in body {
                            heard.mark(pacing.uptime())
                            for byte in chunk {
                                if let event = reader.feed(byte), await !handle(event) { return .done }
                            }
                        }
                    } catch {
                        return .broken
                    }
                    return .closed
                }
                // A refusal's body is small; a proxy's page is not worth more.
                var data = Data()
                do {
                    for try await chunk in body {
                        data.append(chunk)
                        if data.count > 65_536 { break }
                    }
                } catch {}
                let wait = retryAfter(response)
                let problem = APIError.from(status: response.statusCode, data: data, retryAfter: wait)
                switch response.statusCode {
                case 401:
                    if problem.code == .reauth_required {
                        return .refused(SignInError.reauthRequired(
                            Reauthentication(maxAge: SignInSession.maxAge(response), signInID: signInID)))
                    }
                    // Once more with a fresh token.
                    if refused != nil { return .refused(problem) }
                    refused = token
                case 300..<400:
                    return .refused(SignInError.serverRedirected)
                case 408, 425, 429, 500...:
                    return .unreachable(retryAfter: wait, error: problem)
                default:
                    return .refused(problem)
                }
            }
        } catch let error as SignInError {
            if case .unavailable(let wait) = error { return .unreachable(retryAfter: wait, error: error) }
            // The token file could not be read or written: it may be next time.
            if case .storage = error { return .unreachable(retryAfter: nil, error: error) }
            return .refused(error)
        } catch let error as APIError {
            return .refused(error)
        } catch is CancellationError {
            return .closed
        } catch {
            // A token store that cannot be read, and the like.
            return .unreachable(retryAfter: nil, error: SignInError.unavailable(retryAfter: nil))
        }
    }
}
