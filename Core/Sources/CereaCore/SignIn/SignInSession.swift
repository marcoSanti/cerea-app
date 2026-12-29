import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The app's sign-in with one server. A refresh token works once, so only one may refresh: `shared`
/// gives everyone in the process the same session for a store and server.
public actor SignInSession {
    public enum SignOutResult: Equatable, Sendable {
        case revoked
        /// Removed from this device only: the server could not be told. It ends the sign-in itself
        /// after 30 unused days, or the user removes it in Settings.
        case removedHereOnly
        case notSignedIn
    }

    /// The server takes a rotated refresh token again for 30 seconds; this is less a margin.
    private static let retryWindow: TimeInterval = 25
    /// How often one refresh or revoke is sent before giving up.
    private static let sends = 3
    /// Waited before sending a refresh again when the server did not say how long.
    private static let pause: TimeInterval = 5
    /// The longest `Retry-After` a revoke waits for.
    private static let revokeWait: TimeInterval = 10

    public nonisolated let server: URL
    /// The certificates the user trusts, kept beside the tokens.
    public nonisolated let trust: ServerTrust
    private nonisolated let key: String
    private let store: TokenStore
    private let http: SignInHTTP
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var discovered: SignInDiscovery?
    private var refreshing: Task<Token, Error>?
    /// A completed sign-in or a sign-out under way; no refresh starts meanwhile.
    private var exclusive: Task<Void, Never>?
    /// A pair the server gave that could not be saved yet. It is not handed out until it is.
    private var unsaved: SignInEntry?
    /// No refresh between these: `set` tells when the clock has been set back since.
    private var notBefore: (set: Date, until: Date)?
    /// A refresh token that may or may not have been rotated, and when it was first sent.
    private var unsure: (token: String, since: Date)?
    /// Whether the refresh under way got an answer that says nothing about the rotation.
    private var doubtful = false
    /// Callers with a good token, who wait for the refresh only until it is in doubt.
    private var patient: [CheckedContinuation<Bool, Never>] = []
    /// The `state` of each attempt whose code was sent: a second use would end its sign-in.
    private var spent: Set<String> = []
    /// Callers waiting for the refresh under way, told to the tests.
    var onWaiting: (@Sendable (Int) -> Void)?
    var onExclusive: (@Sendable () -> Void)?
    /// A caller of the token that waits for a sign-in or sign-out, told to the tests.
    var onBlocked: (@Sendable () -> Void)?
    private var waiting = 0

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var sessions: [String: SignInSession] = [:]
    }

    private static let registry = Registry()

    /// The session for this server's address and store, made on first use and kept while the
    /// process runs: it remembers what the store does not (discovery, codes sent, a pair not saved).
    public static func shared(server: URL, store: TokenStore) throws -> SignInSession {
        let address = try SignInDiscovery.serverAddress(server.absoluteString)
        // Resolved the same before and after the directory exists.
        let directory = PrivateDirectory.resolve(store.directory)
        let key = "\(directory)\n\(address.absoluteString)"
        registry.lock.lock(); defer { registry.lock.unlock() }
        if let session = registry.sessions[key] { return session }
        let session = try SignInSession(server: address, store: store, now: { Date() })
        registry.sessions[key] = session
        return session
    }

    /// The same for the address as the user typed it.
    public static func shared(typed: String, store: TokenStore) throws -> SignInSession {
        try shared(server: SignInDiscovery.serverAddress(typed), store: store)
    }

    /// Only for tests, which need their own clock: the app uses `shared`.
    init(server: URL, store: TokenStore, now: @escaping @Sendable () -> Date, timeout: TimeInterval = 10,
         sending: (@Sendable (URLRequest) -> Void)? = nil,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
             try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
         }) throws {
        self.server = try SignInDiscovery.serverAddress(server.absoluteString)
        self.sleep = sleep
        key = self.server.absoluteString
        self.store = store
        self.now = now
        trust = ServerTrust.shared(directory: store.directory)
        http = SignInHTTP(timeout: timeout, sending: sending, trust: trust)
    }

    /// Returns once no refresh is under way, for the tests.
    func settle() async {
        while let flight = refreshing { _ = await flight.result }
    }

    func watchWaiting(_ told: @escaping @Sendable (Int) -> Void) { onWaiting = told }
    func watchExclusive(_ told: @escaping @Sendable () -> Void) { onExclusive = told }
    func watchBlocked(_ told: @escaping @Sendable () -> Void) { onBlocked = told }

    // MARK: Signing in

    public func discovery() async throws -> SignInDiscovery {
        if let discovered { return discovered }
        let found = try await SignInDiscovery.fetch(server: server, http: http)
        discovered = found
        return found
    }

    /// The address to open in the browser. `appName` and `deviceName` are cleaned to the server's
    /// rules. `renewing` comes from `reauthRequired`: the app keeps its name then. It
    /// throws `notSignedIn` when nobody is signed in any more.
    public func start(appName: String, deviceName: String, redirectURI: String,
                      renewing: Reauthentication? = nil) async throws -> SignInAttempt {
        let found = try await discovery()
        var client = SignInName.clean(appName)
        var device = SignInName.clean(deviceName, fallback: "This device")
        var renewed: String?
        if let renewing {
            guard let held = try current() else { throw SignInError.notSignedIn }
            // The server cannot renew a sign-in that has ended or that another has replaced: it only
            // asks for a recent one.
            if held.signInID == renewing.signInID, !held.ended {
                (client, device, renewed) = (held.clientID, held.deviceName, renewing.signInID)
            }
        }
        return try SignInAttempt(discovery: found, redirectURI: redirectURI, clientID: client, deviceName: device,
                                 maxAge: renewing?.maxAge, renewing: renewed)
    }

    /// Checks what came back, exchanges the code and saves the tokens. A different account than the
    /// one kept for this server is refused with `differentAccount`, unless `replacingAccount`.
    public func finish(_ attempt: SignInAttempt, _ answer: SignInReturn, replacingAccount: Bool = false) async throws {
        // An attempt of another server's session must not be saved here.
        guard attempt.discovery == discovered else { throw SignInError.unsafeAddress }
        let code = try attempt.code(from: answer)
        try await exclusively { try await self.exchange(attempt, code: code, replacingAccount: replacingAccount) }
    }

    private func exchange(_ attempt: SignInAttempt, code: String, replacingAccount: Bool) async throws {
        // Read first, so a store that cannot be read does not cost the code.
        let before = try current()
        guard spent.insert(attempt.state).inserted else { throw SignInError.codeRefused }
        let sent = now()
        let data: Data, response: HTTPURLResponse
        do {
            // Never repeated: a code used twice ends the sign-in it made.
            (data, response) = try await http.postForm(attempt.discovery.token, [
                ("grant_type", "authorization_code"), ("code", code), ("client_id", attempt.clientID),
                ("redirect_uri", attempt.redirectURI), ("code_verifier", attempt.verifier),
            ])
        } catch {
            throw SignInError.unavailable(retryAfter: nil)
        }
        guard response.statusCode == 200 else {
            if response.statusCode == 400, Self.oauthError(data) == "invalid_grant" { throw SignInError.codeRefused }
            throw Self.failure(response)
        }
        var entry = try Self.entry(data, sent: sent, clientID: attempt.clientID, deviceName: attempt.deviceName)

        func refuse(_ error: SignInError) async -> SignInError {
            await revoke(entry.refreshToken, at: attempt.discovery)
            return error
        }
        // The server renews only the user's own sign-in, so the same id is the same account.
        if let renewing = attempt.renewing, entry.signInID != renewing { throw await refuse(.differentAccount) }
        let account = try? await fetchMe(attempt.discovery, token: entry.accessToken).user
        // Read again: `me` may have stored the account meanwhile.
        let held: SignInEntry?
        do { held = try current() } catch { held = before }
        // A sign-out wins over a browser window opened before it.
        if attempt.renewing != nil, held == nil { throw await refuse(.notSignedIn) }
        let renewsHeld = attempt.renewing != nil && held?.signInID == attempt.renewing
        if renewsHeld { entry.account = held?.account }
        if let account { entry.account = account }
        if !renewsHeld, let held, !replacingAccount {
            guard let account else { throw await refuse(.unavailable(retryAfter: nil)) }
            guard let kept = held.account else { throw await refuse(.unknownKeptAccount) }
            if !kept.matches(account) { throw await refuse(.differentAccount) }
        }
        notBefore = nil
        let pending = unsaved
        do {
            try keep(entry)
        } catch {
            // A renewal of the sign-in held stays in memory: its old tokens are already dead.
            if held?.signInID != entry.signInID {
                unsaved = pending
                await revoke(entry.refreshToken, at: attempt.discovery)
            }
            throw error
        }
        // The sign-in this one replaces would stay listed in Settings.
        if let held, held.signInID != entry.signInID { await revoke(held.refreshToken, at: attempt.discovery) }
    }

    // MARK: Using it

    /// False when nobody is signed in or the sign-in ended.
    public func isSignedIn() throws -> Bool {
        try current().map { !$0.ended } ?? false
    }

    /// Who is signed in, as last known; nil also when the server has not said yet.
    public func signedInAccount() throws -> SignInAccount? {
        guard let entry = try current(), !entry.ended else { return nil }
        return entry.account
    }

    /// A valid access token, refreshed first when it is about to expire.
    public func accessToken() async throws -> String {
        try await token(replacing: nil).access
    }

    /// The request with the access token on it, for what cannot go through `send` (a stream). After
    /// a 401, give the token that was refused and it is refreshed first.
    func authorised(_ request: URLRequest, refused: String? = nil) async throws
        -> (request: URLRequest, token: String, signInID: String) {
        try checkOwn(request)
        let used = try await token(replacing: refused)
        var request = request
        request.setValue("Bearer \(used.access)", forHTTPHeaderField: "Authorization")
        return (request, used.access, used.signInID)
    }

    private func checkOwn(_ request: URLRequest) throws {
        guard let url = request.url, url.user == nil, url.password == nil,
              Server.origin(of: SignInDiscovery.canonical(url)) == Server.origin(of: server) else {
            throw SignInError.unsafeAddress
        }
    }

    /// Sends a request to this server with the access token. A 401 refreshes and repeats it once;
    /// `reauth_required` is thrown. Other statuses are the caller's.
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await send(request, alone: false)
    }

    /// `alone`: see `SignInHTTP.send`.
    func send(_ request: URLRequest, alone: Bool) async throws -> (Data, HTTPURLResponse) {
        let (data, response, _) = try await authorisedSend(request, alone: alone)
        return (data, response)
    }

    /// `send`, also saying which sign-in the answer is to.
    private func authorisedSend(_ request: URLRequest, alone: Bool = false) async throws -> (Data, HTTPURLResponse, signInID: String) {
        try checkOwn(request)
        var used = try await token(replacing: nil)
        var repeated = false
        while true {
            var authorised = request
            authorised.setValue("Bearer \(used.access)", forHTTPHeaderField: "Authorization")
            let data: Data, response: HTTPURLResponse
            do {
                (data, response) = try await http.send(authorised, alone: alone)
            } catch let error as SignInError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw SignInError.unavailable(retryAfter: nil)
            }
            // 304 is an answer to `If-None-Match`, not a redirect.
            if (300..<400).contains(response.statusCode), response.statusCode != 304 { throw SignInError.serverRedirected }
            guard response.statusCode == 401 else { return (data, response, used.signInID) }
            if Self.problemCode(data) == "reauth_required" {
                throw SignInError.reauthRequired(Reauthentication(maxAge: Self.maxAge(response), signInID: used.signInID))
            }
            if repeated { return (data, response, used.signInID) }
            let next = try await token(replacing: used.access)
            // Not repeated as someone else, should another sign-in have replaced this one.
            if next.signInID != used.signInID { return (data, response, used.signInID) }
            (used, repeated) = (next, true)
        }
    }

    public func me() async throws -> Me {
        let found = try await discovery()
        var request = URLRequest(url: found.apiBase.appendingPathComponent("me"))
        request.timeoutInterval = http.timeout
        let (data, response, asked) = try await authorisedSend(request)
        let me = try Self.me(data, response)
        // Kept for comparing with whoever signs in next.
        if let user = me.user, var entry = try current(), entry.signInID == asked, entry.account != user {
            entry.account = user
            try keep(entry)
        }
        return me
    }

    /// Removes the sign-in here, then ends it on the server. Until the server was asked, the entry is
    /// kept aside, not signed in, so that an interrupted sign-out is finished by calling this again.
    /// Throws `storage` when it could not be removed here (the server is still asked).
    public func signOut() async throws -> SignOutResult {
        try await exclusively {
            let aside = "leaving " + self.key
            let held = try self.current()
            self.unsaved = nil
            var kept: (any Error)?
            if let held {
                do {
                    // What was not saved yet is the pair the server knows.
                    try self.store.set(held, for: self.key)
                    try self.store.move(self.key, to: aside)
                } catch { kept = error }
            }
            guard let entry = try held ?? self.store.entry(aside) else { return .notSignedIn }
            var told = false
            if let found = try? await self.discovery() { told = await self.revoke(entry.refreshToken, at: found) }
            try? self.store.set(nil, for: aside)
            if let kept { throw kept }
            return told ? .revoked : .removedHereOnly
        }
    }

    // MARK: Inside

    private func current() throws -> SignInEntry? {
        if let unsaved { return unsaved }
        return try store.entry(key)
    }

    private func keep(_ entry: SignInEntry) throws {
        unsaved = entry
        try store.set(entry, for: key)
        unsaved = nil
    }

    /// Runs `body` alone, after the refresh under way. It is a task of its own, so a cancelled caller
    /// does not stop it: a sign-out or a finished sign-in always revokes what it has to.
    private func exclusively<T: Sendable>(_ body: @escaping () async throws -> T) async throws -> T {
        while let other = exclusive { await other.value }
        let task = Task { () throws -> T in
            defer { self.exclusive = nil }
            while let flight = self.refreshing { _ = await flight.result }
            return try await body()
        }
        exclusive = Task { _ = await task.result }
        onExclusive?()
        return try await task.value
    }

    private typealias Token = (access: String, signInID: String)

    private func token(replacing stale: String?) async throws -> Token {
        while let other = exclusive {
            onBlocked?()
            await other.value
        }
        try Task.checkCancellation()
        if refreshing == nil {
            guard let entry = try current() else { throw SignInError.notSignedIn }
            if entry.ended { throw SignInError.signInRequired }
            // A pair not saved yet is saved before anything else.
            if unsaved != nil { try keep(entry) }
            let time = now()
            if entry.accessToken != stale {
                if stale != nil || time < entry.refreshAt { return (entry.accessToken, entry.signInID) }
            }
            if let notBefore, time >= notBefore.set, time < notBefore.until {
                if stale == nil, time < entry.expiresAt { return (entry.accessToken, entry.signInID) }
                throw SignInError.unavailable(retryAfter: notBefore.until.timeIntervalSince(time).rounded(.up))
            }
            // Its own task: a caller that is cancelled does not cancel what the others wait for.
            refreshing = Task {
                defer {
                    self.refreshing = nil
                    self.release(doubt: false)
                    self.doubtful = false
                }
                // The server keeps the sign-in's id over a refresh.
                return (try await self.refresh(entry, stale: stale), entry.signInID)
            }
        }
        let flight = refreshing!
        waiting += 1
        onWaiting?(waiting)
        // A token that still works is not held back by the repeats.
        if stale == nil, let held = try? current(), !held.ended, now() < held.expiresAt, await inDoubt(), now() < held.expiresAt {
            waiting -= 1
            try Task.checkCancellation()
            return (held.accessToken, held.signInID)
        }
        let result = await flight.result
        waiting -= 1
        try Task.checkCancellation()
        let token = try result.get()
        // After a 429 the refresh gives the old token back: no use to who had it refused.
        if token.access == stale {
            let left = notBefore.map { $0.until.timeIntervalSince(now()).rounded(.up) }
            throw SignInError.unavailable(retryAfter: left.flatMap { $0 > 0 ? $0 : nil })
        }
        return token
    }

    /// Waits until the refresh under way is over (false) or in doubt (true).
    private func inDoubt() async -> Bool {
        if doubtful { return true }
        return await withCheckedContinuation { patient.append($0) }
    }

    private func release(doubt: Bool) {
        let waiters = patient
        patient = []
        for waiter in waiters { waiter.resume(returning: doubt) }
    }

    /// Sends the refresh token, and again while the answer does not say whether it was rotated: no
    /// answer, a proxy's 502 or 504, or the server's 503. All within the server's window, counted from
    /// the first send. Before the next send it waits for `Retry-After`, or `pause` without one that
    /// fits; when neither fits it sends at once. No more sends once a sign-out or sign-in waits.
    ///
    /// Once the window is over the token is kept, and the next use sends it: if it was not rotated it
    /// works; if it was, the pair made then is lost anyway and the answer is "sign in again".
    private func rotate(_ token: String, at url: URL, _ form: [(String, String)]) async -> (answer: (Data, HTTPURLResponse)?, sent: Date) {
        let earlier = unsure.flatMap { $0.token == token && now().timeIntervalSince($0.since) < Self.retryWindow ? $0.since : nil }
        let first = earlier ?? now()
        var attempt = 1
        while true {
            let sent = now()
            let answer = try? await http.postForm(url, form)
            let status = answer?.1.statusCode
            if let status, ![502, 503, 504].contains(status) {
                // A 429 says nothing about an earlier send.
                if status != 429 { unsure = nil }
                return (answer, sent)
            }
            unsure = (token, first)
            doubtful = true
            release(doubt: true)
            // `unsure` stays, and a revoke ends the whole token family, rotated or not.
            if attempt == Self.sends || exclusive != nil { return (answer, sent) }
            let asked = status == 503 ? answer.flatMap { retryAfter($0.1) } : nil
            let elapsed = now().timeIntervalSince(first)
            if let wait = [asked, Self.pause].compactMap({ $0 }).first(where: { $0 > 0 && elapsed + $0 < Self.retryWindow }) {
                try? await sleep(wait)
            }
            if exclusive != nil || now().timeIntervalSince(first) >= Self.retryWindow { return (answer, sent) }
            attempt += 1
        }
    }

    private func refresh(_ entry: SignInEntry, stale: String?) async throws -> String {
        let found = try await discovery()
        let form = [("grant_type", "refresh_token"), ("refresh_token", entry.refreshToken), ("client_id", entry.clientID)]
        let (answer, sent) = await rotate(entry.refreshToken, at: found.token, form)
        guard let (data, response) = answer else { throw SignInError.unavailable(retryAfter: nil) }
        // The entry as it is now: `me` may have stored the account meanwhile.
        // A store that cannot be read must not cost the new pair.
        let latest = (try? current()).flatMap { $0.signInID == entry.signInID ? $0 : nil } ?? entry
        if response.statusCode == 200 {
            var new = try Self.entry(data, sent: sent, clientID: entry.clientID, deviceName: entry.deviceName)
            new.account = latest.account
            try keep(new)
            notBefore = nil
            return new.accessToken
        }
        if response.statusCode == 400, Self.oauthError(data) == "invalid_grant" {
            var ended = latest
            ended.ended = true
            try keep(ended)
            throw SignInError.signInRequired
        }
        var error = Self.failure(response)
        // An earlier send of this token may have rotated it.
        let doubted = unsure.flatMap { $0.token == entry.refreshToken ? $0.since : nil }
        if case .unavailable(let asked) = error, var wait = asked {
            let time = now()
            // In doubt, a send helps only inside the window, so do not wait past it.
            if let left = doubted?.addingTimeInterval(Self.retryWindow).timeIntervalSince(time), left > 0, left < wait {
                wait = left
                error = .unavailable(retryAfter: left.rounded(.up))
            }
            notBefore = (time, time.addingTimeInterval(wait))
        }
        // Not rotated, so a token that has not expired still works. After no answer or a 502, 503 or
        // 504, callers with such a token have it already.
        if response.statusCode == 429, doubted == nil, stale == nil, now() < entry.expiresAt { return entry.accessToken }
        throw error
    }

    /// Only called inside `exclusively`, so a cancelled caller does not stop it. Repeated after a 503
    /// that says when; revoking twice does no harm.
    @discardableResult
    private func revoke(_ token: String, at found: SignInDiscovery) async -> Bool {
        var attempt = 1
        while let (_, response) = try? await http.postForm(found.revoke, [("token", token)]) {
            if response.statusCode == 200 { return true }
            guard response.statusCode == 503, attempt < Self.sends,
                  let wait = retryAfter(response), wait <= Self.revokeWait else { return false }
            try? await sleep(wait)
            attempt += 1
        }
        return false
    }

    private func fetchMe(_ found: SignInDiscovery, token: String) async throws -> Me {
        var request = URLRequest(url: found.apiBase.appendingPathComponent("me"))
        request.timeoutInterval = http.timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await http.send(request)
        return try Self.me(data, response)
    }

    private static func me(_ data: Data, _ response: HTTPURLResponse) throws -> Me {
        guard response.statusCode == 200 else { throw failure(response) }
        guard let me = try? JSONDecoder().decode(Me.self, from: data) else { throw SignInError.badResponse(status: 200) }
        return me
    }

    private struct TokenAnswer: Decodable {
        var access_token: String
        var refresh_token: String
        var token_type: String
        var expires_in: Int
        var sign_in_id: String
    }

    private static func entry(_ data: Data, sent: Date, clientID: String, deviceName: String) throws -> SignInEntry {
        guard let t = try? JSONDecoder().decode(TokenAnswer.self, from: data), t.token_type.lowercased() == "bearer",
              !t.access_token.isEmpty, !t.refresh_token.isEmpty, !t.sign_in_id.isEmpty else {
            throw SignInError.badResponse(status: 200)
        }
        let life = TimeInterval(max(0, t.expires_in))
        // A minute early, or a quarter of a short life.
        return SignInEntry(accessToken: t.access_token, refreshToken: t.refresh_token,
                           expiresAt: sent.addingTimeInterval(life), refreshAt: sent.addingTimeInterval(life - min(60, life / 4)),
                           signInID: t.sign_in_id, clientID: clientID, deviceName: deviceName)
    }

    private static func failure(_ response: HTTPURLResponse) -> SignInError {
        switch response.statusCode {
        case 300..<400: return .serverRedirected
        case 429, 500..<600: return .unavailable(retryAfter: retryAfter(response))
        default: return .badResponse(status: response.statusCode)
        }
    }

    private static func oauthError(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
    }

    private static func problemCode(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["code"] as? String
    }

    /// `max_age="…"` of the RFC 9470 challenge.
    static func maxAge(_ response: HTTPURLResponse) -> Int? {
        guard let challenge = response.value(forHTTPHeaderField: "WWW-Authenticate"),
              let found = challenge.range(of: #"max_age="?[0-9]{1,9}"#, options: .regularExpression) else { return nil }
        return Int(challenge[found].drop { !$0.isNumber })
    }
}
