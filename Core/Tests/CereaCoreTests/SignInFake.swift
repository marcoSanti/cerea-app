#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import CereaCore

/// The tests' only use of real time: ends a test that hangs. A stuck await cannot be failed from
/// outside, so the whole run stops, naming the test.
final class Watchdog {
    private let timer = DispatchSource.makeTimerSource(queue: .global())

    init(_ test: String, seconds: Int = 60) {
        timer.schedule(deadline: .now() + .seconds(seconds))
        timer.setEventHandler { fatalError("\(test) did not finish in \(seconds) s") }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

/// Time the tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return time }
    func advance(_ seconds: TimeInterval) { lock.lock(); time += seconds; lock.unlock() }
    private var naps: [TimeInterval] = []
    var slept: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return naps }
    /// A sleep that takes no real time: the clock moves on.
    func sleep(_ seconds: TimeInterval) { lock.lock(); naps.append(seconds); time += seconds; lock.unlock() }
}

/// A Cerea as far as an app sees it: discovery, consent, token, revoke and me under `/chat`, with
/// PKCE, codes and refresh tokens that work once, and rotation.
final class FakeCerea: @unchecked Sendable {
    struct Request {
        var method: String, path: String
        var headers: [String: String]
        var body: String
        var data = Data()
        /// Which connection it came on, counted from the first.
        var connection = 0
    }

    /// An API route of the tests, below `/chat/api/v3`, reached with a good token.
    struct Reply {
        var status = 200
        var headers: [String] = []
        var body = Data()
        /// Writes the body itself and the connection closes when it returns.
        var stream: (@Sendable (FakeStream) -> Void)?
        /// Held back this long, so that a test can act while the request is on its way.
        var delay: TimeInterval = 0

        static func json(_ text: String, status: Int = 200, headers: [String] = []) -> Reply {
            Reply(status: status, headers: headers + ["Content-Type: application/json"], body: Data(text.utf8))
        }
    }

    private struct SignIn {
        var user: SignInAccount
        var appName: String
        var access = "", refresh = "", previous = ""
        var rotatedAt = Date.distantPast
        var pairUsed = false
        var ended = false
        var spent: Set<String> = []
        /// The code that made this token family.
        var code = ""
    }

    private struct Code {
        var challenge: String, redirect: String, client: String, user: SignInAccount
        var renew: String?
        var used = false
        var signIn: String?
    }

    private let lock = NSLock()
    private let clock: TestClock
    private var fd: Int32 = -1
    private var stopping = false
    private(set) var port = 0
    private var codes: [String: Code] = [:]
    private var signIns: [String: SignIn] = [:]
    private var counter = 0
    private var log: [Request] = []

    // What the tests set. Guarded by `lock` through `set`.
    var user = SignInAccount(id: "u1", username: "ada", name: "Ada", email: "ada@example.org")
    var discoveryOverride: (status: Int, body: String)?
    var tokenFailures: [(status: Int, retryAfter: Int?)] = []
    /// Token answers to lose after the request has been acted on.
    var lostAnswers = 0
    /// Token requests to act on and then answer as an unexpected failure: 503 with this `Retry-After`.
    var failuresAfterActing = 0
    var failureRetryAfter = 5
    /// Revocations to answer as an unexpected failure, nothing done.
    var revokeFailures = 0
    var lifetime = 900
    var redirectTo: [String: String] = [:]
    var reauthOnMe = false
    /// The revision of the contract that discovery names.
    var revision = 1
    var refuseAccess = false
    var meStatus: Int?
    var revokeStatus: Int?
    var meExtra = ""
    /// `me` as before the server gave `user.id`.
    var omitsUserID = false
    /// A request whose path ends in `holdPath` has its answer made and then waits here until the test
    /// lets it go.
    var hold: DispatchSemaphore?
    var held: (@Sendable () -> Void)?
    var holdPath = "/auth/token"
    /// Keeps a connection open after an API answer, as a real server does. Linux's URLSession can
    /// stall when many connections open and close at once.
    var keepAlive = false
    /// Nil falls through to the routes above.
    var routes: (@Sendable (Request) -> Reply?)?

    var address: URL { URL(string: "http://127.0.0.1:\(port)/chat")! }
    var issuer: String { address.absoluteString }

    init(clock: TestClock) throws {
        self.clock = clock
        (fd, port) = try LoopbackSocket.open()
        guard listen(fd, 64) == 0 else { throw LoopbackSocket.Unavailable(description: "listen failed") }
        let socket = fd
        let closed = closed
        Thread {
            var accepted = 0
            while !self.locked({ self.stopping }) {
                guard LoopbackSocket.readable(socket) else { continue }
                let client = accept(socket, nil, nil)
                if client >= 0, !LoopbackSocket.withoutSIGPIPE(client) { close(client); continue }
                if client >= 0 {
                    accepted += 1
                    let connection = accepted
                    Thread { while self.serve(client, connection) {}; close(client) }.start()
                }
            }
            close(socket)
            closed.signal()
        }.start()
    }

    private let closed = DispatchSemaphore(value: 0)

    /// Returns once nothing listens any more.
    func stop() {
        if locked({ let was = stopping; stopping = true; return was }) { return }
        closed.wait()
        // Streams see `stopping` and end.
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    func set(_ change: (FakeCerea) -> Void) { locked { change(self) } }

    var requests: [Request] { locked { log } }
    func requests(_ suffix: String) -> [Request] { requests.filter { $0.path.hasSuffix(suffix) } }
    func grants(_ type: String) -> Int { requests("/auth/token").filter { $0.body.contains("grant_type=\(type)") }.count }
    var liveSignIns: Int { locked { signIns.values.filter { !$0.ended }.count } }
    func isLive(_ id: String) -> Bool { locked { signIns[id].map { !$0.ended } ?? false } }
    /// As if the access token had been refused: it stops working, the refresh token still does.
    func expireAccessTokens() { locked { for id in signIns.keys { signIns[id]!.access = "gone" } } }
    func endAll() { locked { for id in signIns.keys { signIns[id]!.ended = true } } }

    private func next(_ prefix: String) -> String { counter += 1; return "\(prefix)\(counter)-SECRET" }

    /// The consent page and the user's click: the query the browser takes back to the app, or nil
    /// where Cerea shows an error page and redirects nowhere. For a `sign_in_id` that has ended, or
    /// is not this user's and app's, the click is the page's "Back to the app" link.
    func consent(_ url: URL, allow: Bool = true) -> String? {
        locked {
            guard url.path == "/chat/app-sign-in",
                  let q = FormEncoding.decode(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""),
                  q["response_type"] == "code", q["code_challenge_method"] == "S256",
                  let challenge = q["code_challenge"], challenge.count == 43, let state = q["state"], state.count == 43,
                  let redirect = q["redirect_uri"], let client = q["client_id"], let device = q["device_name"],
                  SignInName.clean(client) == client, SignInName.clean(device, fallback: "-") == device else { return nil }
            var renew: String?
            if let id = q["sign_in_id"] {
                guard let old = signIns[id], !old.ended, old.user == user, old.appName == client else {
                    return FormEncoding.encode([("error", "invalid_request"), ("error_description", "unknown_sign_in_id"),
                                                ("state", state), ("iss", issuer)])
                }
                renew = id
            }
            var answer = [("state", state), ("iss", issuer)]
            if allow {
                let code = next("code")
                codes[code] = Code(challenge: challenge, redirect: redirect, client: client, user: user, renew: renew)
                answer.append(("code", code))
            } else {
                answer.append(("error", "access_denied"))
            }
            return FormEncoding.encode(answer)
        }
    }

    private static func challenge(_ verifier: String) -> String {
        let hex = Array(Digest256.hex(of: Data(verifier.utf8)))
        let bytes = stride(from: 0, to: 64, by: 2).map { UInt8(String(hex[$0..<$0 + 2]), radix: 16)! }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func pair(_ id: String) -> String {
        signIns[id]!.access = next("cerea_at_")
        signIns[id]!.refresh = next("cerea_rt_")
        signIns[id]!.pairUsed = false
        return json(["access_token": signIns[id]!.access, "refresh_token": signIns[id]!.refresh,
                     "token_type": "Bearer", "expires_in": lifetime, "sign_in_id": id, "unknown": true])
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func token(_ form: [String: String]) -> (Int, String) {
        let refused = (400, json(["error": "invalid_grant"]))
        switch form["grant_type"] {
        case "authorization_code":
            guard let value = form["code"], let code = codes[value] else { return refused }
            if code.used {
                // As the real server: a second use ends what the first one made.
                if let id = code.signIn, signIns[id]?.code == value { signIns[id]!.ended = true }
                return refused
            }
            codes[value]!.used = true
            guard form["client_id"] == code.client, form["redirect_uri"] == code.redirect,
                  Self.challenge(form["code_verifier"] ?? "") == code.challenge else { return refused }
            let id = code.renew ?? next("signin")
            codes[value]!.signIn = id
            signIns[id] = SignIn(user: code.user, appName: code.client, code: value)
            return (200, pair(id))
        case "refresh_token":
            let sent = form["refresh_token"] ?? ""
            guard let (id, s) = signIns.first(where: { $0.value.refresh == sent || $0.value.spent.contains(sent) }),
                  !s.ended, form["client_id"] == s.appName else { return refused }
            let current = s.refresh == sent
            let retry = !current && s.previous == sent && !s.pairUsed && clock.now.timeIntervalSince(s.rotatedAt) <= 30
            guard current || retry else { signIns[id]!.ended = true; return refused }
            signIns[id]!.spent.insert(s.refresh)
            if current { signIns[id]!.previous = sent; signIns[id]!.rotatedAt = clock.now }
            return (200, pair(id))
        default:
            return (400, json(["error": "unsupported_grant_type"]))
        }
    }

    private func problem(_ status: Int, _ code: String) -> String {
        json(["type": "urn:cerea:error:\(code)", "title": code, "status": status, "detail": code, "code": code, "requestId": "r"])
    }

    private func unexpected(_ retryAfter: Int) -> (Int, [String], String) {
        (503, ["Retry-After: \(retryAfter)"],
         json(["error": "temporarily_unavailable", "error_description": "Try again shortly."]))
    }

    private func answer(_ r: Request) -> (Int, [String], String) {
        if let to = redirectTo.first(where: { r.path.hasSuffix($0.key) })?.value { return (307, ["Location: \(to)"], "") }
        let cookie = ["Set-Cookie: session=abc; Path=/"]
        switch r.path {
        case "/chat/api/v3/discovery":
            if let d = discoveryOverride { return (d.status, [], d.body) }
            return (200, cookie, json(["name": "Fake", "apiBasePath": "/chat/api/v3", "issuer": issuer, "new": [1],
                                       "versions": [["version": "v3", "status": "preview", "revision": revision]],
                                       "signIn": ["available": true, "authorize": "/chat/app-sign-in",
                                                  "token": "/chat/api/v3/auth/token", "revoke": "/chat/api/v3/auth/revoke"]]))
        case "/chat/api/v3/auth/token":
            if !tokenFailures.isEmpty {
                let f = tokenFailures.removeFirst()
                return (f.status, f.retryAfter.map { ["Retry-After: \($0)"] } ?? [], json(["error": "temporarily_unavailable"]))
            }
            let (status, body) = token(FormEncoding.decode(r.body) ?? [:])
            if failuresAfterActing > 0 {
                failuresAfterActing -= 1
                return unexpected(failureRetryAfter)
            }
            return (status, cookie, body)
        case "/chat/api/v3/auth/revoke":
            if let revokeStatus { return (revokeStatus, [], "{}") }
            if revokeFailures > 0 {
                revokeFailures -= 1
                return unexpected(5)
            }
            let sent = FormEncoding.decode(r.body)?["token"] ?? ""
            // As the real server: a spent refresh token still names its family.
            for (id, s) in signIns where s.refresh == sent || s.access == sent || s.spent.contains(sent) {
                signIns[id]!.ended = true
            }
            return (200, [], "{}")
        default:
            guard r.path.hasPrefix("/chat/api/v3/") else { return (404, [], "<html>") }
            let bearer = String((r.headers["authorization"] ?? "").dropFirst("Bearer ".count))
            guard !refuseAccess, let (id, s) = signIns.first(where: { $0.value.access == bearer && !$0.value.ended }) else {
                return (401, ["WWW-Authenticate: Bearer error=\"invalid_token\""], problem(401, "invalid_token"))
            }
            signIns[id]!.pairUsed = true
            if reauthOnMe {
                return (401, ["WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\""],
                        problem(401, "reauth_required"))
            }
            if let meStatus { return (meStatus, ["Retry-After: 5"], problem(meStatus, "unavailable")) }
            let user: [String: Any] = ["username": s.user.username ?? NSNull(), "name": s.user.name ?? NSNull(),
                                       "email": s.user.email ?? NSNull(), "avatarUrl": NSNull()]
            // The server always gives an id, one per user.
            var named = user
            if !omitsUserID { named["id"] = s.user.id ?? "id-" + (s.user.username ?? s.user.email ?? "") }
            var body = json(["user": named, "version": "0.96.0", "features": ["chat": false, "projects": true],
                             "client": ["kind": "app", "appName": s.appName, "deviceName": "d"],
                             "limits": ["maxAttachmentBytes": 10, "messagesPerMinute": NSNull()], "later": 1])
            if !meExtra.isEmpty { body = meExtra }
            return (200, [], body)
        }
    }

    var isStopping: Bool { locked { stopping } }

    private func route(_ r: Request) -> Reply? {
        let (handler, known): ((@Sendable (Request) -> Reply?)?, Bool) = locked {
            let bearer = String((r.headers["authorization"] ?? "").dropFirst("Bearer ".count))
            return (routes, !refuseAccess && signIns.values.contains { $0.access == bearer && !$0.ended })
        }
        // Without a good token the route below answers 401.
        guard let handler, known, r.path.hasPrefix("/chat/api/v3/"), let reply = handler(r) else { return nil }
        locked { log.append(r) }
        return reply
    }

    /// Whether the connection stays open for another request.
    private func respond(_ client: Int32, _ r: Request, _ reply: Reply) -> Bool {
        if reply.delay > 0 { Thread.sleep(forTimeInterval: reply.delay) }
        var head = "HTTP/1.1 \(reply.status) X\r\n" + reply.headers.map { $0 + "\r\n" }.joined()
        if reply.stream == nil, !reply.headers.contains(where: { $0.hasPrefix("Content-Length:") }) {
            head += "Content-Length: \(reply.body.count)\r\n"
        }
        let keep = reply.stream == nil && locked { keepAlive }
        head += "Connection: \(keep ? "keep-alive" : "close")\r\n\r\n"
        let out = FakeStream(client: client, server: self)
        guard out.write(Data(head.utf8)) else { return false }
        if let stream = reply.stream { stream(out); return false }
        if r.method != "HEAD", !out.write(reply.body) { return false }
        return keep
    }

    private func serve(_ client: Int32, _ connection: Int) -> Bool {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var request: Request?
        while request == nil {
            while !LoopbackSocket.readable(client) { if isStopping { return false } }
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { return false }
            data.append(contentsOf: buffer[0..<n])
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { continue }
            var lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            var headers: [String: String] = [:]
            for line in lines {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
            }
            let body = data[end.upperBound...]
            if body.count < Int(headers["content-length"] ?? "") ?? 0 { continue }
            request = Request(method: String(first[0]), path: String(first[1]), headers: headers,
                              body: String(decoding: body, as: UTF8.self), data: Data(body), connection: connection)
        }
        let r = request!
        if let reply = route(r) { return respond(client, r, reply) }
        let (status, headers, body, lose, gate, held): (Int, [String], String, Bool, DispatchSemaphore?, (@Sendable () -> Void)?) = locked {
            log.append(r)
            let (status, headers, body) = answer(r)
            var lose = false
            if r.path.hasSuffix("/auth/token"), lostAnswers > 0 { lostAnswers -= 1; lose = true }
            let waits = r.path.hasSuffix(holdPath)
            return (status, headers, body, lose, waits ? hold : nil, waits ? self.held : nil)
        }
        if let gate { held?(); gate.wait() }
        if lose { return false }
        LoopbackSocket.write(client, "HTTP/1.1 \(status) X\r\n" + headers.map { $0 + "\r\n" }.joined()
            + "Content-Length: \(body.utf8.count)\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n\(body)")
        return false
    }
}

/// The open connection a streaming route writes to.
struct FakeStream: @unchecked Sendable {
    let client: Int32
    unowned let server: FakeCerea

    @discardableResult
    func write(_ data: Data) -> Bool {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        let bytes = Array(data)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(client, $0.baseAddress! + sent, bytes.count - sent, flags) }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }

    @discardableResult
    func write(_ text: String) -> Bool { write(Data(text.utf8)) }

    /// Keeps the connection open and silent until the app hangs up or the server stops.
    func waitForHangUp() {
        while !server.isStopping {
            guard LoopbackSocket.readable(client) else { continue }
            var byte: UInt8 = 0
            if recv(client, &byte, 1, 0) <= 0 { return }
        }
    }
}
#endif
