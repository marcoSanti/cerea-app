#if os(macOS) || os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the app keeps between launches: the server's address and a few choices. Nothing secret.
public protocol LivePreferences: AnyObject {
    func string(_ key: String) -> String?
    func set(_ value: String?, forKey key: String)
}

/// The system, as far as the engine needs it.
public struct LiveEnvironment {
    /// Where the tokens (and certificate pins) are kept (a directory of its own under it).
    public var directory: String
    /// When set on Apple platforms, OAuth tokens are stored in the system Keychain under this service name.
    public var keychainService: String? = nil
    /// Downloads made to open a file.
    public var downloads: String
    /// Pasted pictures, kept until they are sent.
    public var pasted: String? = nil
    /// Marks a downloaded file as from the internet; a throw keeps it from being opened.
    public var quarantine: @MainActor (URL) throws -> Void = { _ in }
    /// Words that did not arrive, when the sign-in ends.
    public var returnUnsent: @MainActor ([UnsentText]) -> Void = { _ in }
    /// A new chat got its id on the server.
    public var chatMade: @MainActor (_ was: String, _ id: String) -> Void = { _, _ in }
    /// The account was left: what the system still shows of it goes.
    public var forgetAccount: @MainActor () -> Void = {}
    var thumbnailBytes = 32 * 1024 * 1024
    public var deviceName: String
    public var appName = "Cerea"
    public var preferences: any LivePreferences
    public var openBrowser: @MainActor (URL) -> Void
    public var notify: @MainActor (LiveNotification) -> Void = { _ in }
    public var session: (String, TokenStore) throws -> SignInSession = { try SignInSession.shared(typed: $0, store: $1) }
    /// Why a server did not answer, when the system can tell (a certificate it does not trust).
    public var diagnose: @Sendable (String) async -> LiveSetupProblem? = { _ in nil }
    public var pacing: Pacing = .real

    public init(directory: String, downloads: String, deviceName: String, preferences: any LivePreferences,
                openBrowser: @escaping @MainActor (URL) -> Void) {
        self.directory = directory; self.downloads = downloads; self.deviceName = deviceName
        self.preferences = preferences; self.openBrowser = openBrowser
    }
}

/// Owns the sign-in, the client, the feed, the chat on screen and what is sent, and turns them into
/// `LiveState`. Every change is told through `onChange`; calls return at once and their work goes on
/// in tasks. Each chat keeps its own messages, and a late answer only ever writes to the chat and
/// the account it was asked for, so one chat's text cannot show in another.
@MainActor
public final class ChatEngine {
    let env: LiveEnvironment
    /// Called after one or more changes.
    public var onChange: (() -> Void)?

    var phase = LivePhase.setup(LiveSetup())
    /// Everything that belongs to one sign-in; replaced whole on sign out or another account.
    var account: Account?
    var accountInfo = LiveAccount()
    var networkUp = true
    var reached = true
    var feedLost = false
    var suspended = false
    var appActive = true
    var notice: LiveNotice?
    var noticeCount = 0

    private var changeScheduled = false
    var signInTask: Task<Void, Never>?
    /// Counts sign-outs, so that a sign-in finishing late does not undo one.
    private var signOuts = 0
    /// "Change Server" was chosen, and no other sign-in has been made since.
    private var changingServer = false
    /// A certificate the user turned down, not asked about again until a reload.
    private var dismissedCertificate: String?
    var listener: LoopbackReturn?
    var browserURL: URL?
    /// What to do again once a recent sign-in is done.
    var afterRenewal: (() -> Void)?

    public init(environment: LiveEnvironment) {
        env = environment
        if let server = env.preferences.string(Key.server) {
            accountInfo.server = Self.shown(server)
            if env.preferences.string(Key.signedIn) != nil { phase = .signedIn }
            else { phase = .setup(LiveSetup(address: Self.shown(server))) }
        }
    }

    enum Key {
        static let server = "server", signedIn = "signedIn", account = "account", model = "model", leaving = "leaving"
        /// The server being left whose certificate goes once signed out of it.
        static let forgetting = "forgetting"
    }

    static func shown(_ server: String) -> String {
        var text = server
        for scheme in ["https://"] where text.hasPrefix(scheme) { text.removeFirst(scheme.count) }
        return text
    }

    var tokens: TokenStore {
        let dir = env.directory + "/sign-in"
        if let service = env.keychainService {
            return TokenStore(directory: dir, keychainService: service)
        }
        return TokenStore(directory: dir)
    }

    func changed() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            changeScheduled = false
            onChange?()
        }
    }

    // MARK: Start

    public func start() {
        // A sign-out that was cut off is finished first.
        if let leaving = env.preferences.string(Key.leaving) {
            signInTask = Task { await leave(leaving) }
            if leaving == env.preferences.string(Key.server), env.preferences.string(Key.signedIn) == nil { return changed() }
        }
        guard let server = env.preferences.string(Key.server) else { return }
        signInTask = Task {
            do {
                let session = try env.session(server, tokens)
                watch(session)
                if try await session.isSignedIn() {
                    await enter(session)
                } else {
                    let ended = env.preferences.string(Key.signedIn) != nil
                    env.preferences.set(nil, forKey: Key.signedIn)
                    phase = .setup(LiveSetup(address: Self.shown(server), problem: ended ? .signInEnded : nil))
                }
            } catch {
                phase = .setup(LiveSetup(address: Self.shown(server), problem: .storage))
            }
            changed()
        }
        changed()
    }

    /// Signed in: show what is kept and read the rest.
    func enter(_ session: SignInSession) async {
        watch(session)
        // Another server: the sign-in at the one before is ended.
        if let old = env.preferences.string(Key.server), old != session.server.absoluteString {
            env.preferences.set(nil, forKey: Key.account)
            env.preferences.set(nil, forKey: Key.model)
            env.preferences.set(old, forKey: Key.leaving)
            // Kept on disk: the app may quit before the sign-out there ends.
            env.preferences.set(changingServer ? old : nil, forKey: Key.forgetting)
            Task { await leave(old) }
            wipe()
        }
        changingServer = false
        if account?.session !== session {
            account?.close()
            account = Account(session: session, engine: self)
        }
        guard let account else { return }
        env.preferences.set(session.server.absoluteString, forKey: Key.server)
        env.preferences.set("1", forKey: Key.signedIn)
        accountInfo.server = Self.shown(session.server.absoluteString)
        if let held = try? await session.signedInAccount() { apply(held) }
        phase = .signedIn
        reached = true
        changed()
        account.load()
    }

    func apply(_ user: SignInAccount) {
        accountInfo.name = user.name ?? user.username ?? user.email ?? ""
        accountInfo.email = user.email ?? ""
        guard let account else { return }
        let key = accountInfo.server + "\n" + (user.id ?? user.username ?? user.email ?? "")
        if let held = env.preferences.string(Key.account), held != key {
            env.preferences.set(nil, forKey: Key.model)
            wipe()
        }
        env.preferences.set(key, forKey: Key.account)
        account.key = key
    }

    // MARK: Signing in

    public func submitServer(_ typed: String) {
        // The same host and port again: its certificate is asked about anew. Another address keeps the
        // old trust: a mistyped one changes nothing, and signing out of the old server needs it.
        if changingServer, let old = env.preferences.string(Key.server).flatMap(Self.place),
           let new = (try? SignInDiscovery.serverAddress(typed)).flatMap({ Self.place($0.absoluteString) }), new == old {
            forgetTrust(old)
        }
        dismissedCertificate = nil
        signIn(typed, replacingAccount: false, renewing: nil)
    }

    /// After another account signed in: use it.
    public func switchAccount() {
        guard case .setup(let setup) = phase else { return }
        signIn(setup.address, replacingAccount: true, renewing: nil)
    }

    func signIn(_ typed: String, replacingAccount: Bool, renewing: Reauthentication?) {
        stopSignIn()
        var setup = LiveSetup(address: typed, checking: true)
        if renewing == nil { phase = .setup(setup) }
        changed()
        let signOuts = signOuts
        signInTask = Task {
            var session: SignInSession?
            do {
                let made = try env.session(typed, tokens)
                session = made
                watch(made)
                if let at = Self.place(made.server.absoluteString) { _ = made.trust.takeRefusal(host: at.host, port: at.port) }
                _ = try await made.discovery()
                try Task.checkCancellation()
                let listener = try LoopbackReturn()
                self.listener = listener
                defer { listener.cancel() }
                let attempt = try await made.start(appName: env.appName, deviceName: env.deviceName,
                                                   redirectURI: listener.redirectURI, renewing: renewing)
                try Task.checkCancellation()
                listener.expect(state: attempt.state)
                browserURL = attempt.url
                phase = .signingIn(server: Self.shown(made.server.absoluteString))
                changed()
                env.openBrowser(attempt.url)
                let answer = try await listener.result()
                try await made.finish(attempt, answer, replacingAccount: replacingAccount)
                // The tokens kept are the new ones now, whatever was pressed meanwhile: they are used.
                guard self.signOuts == signOuts else { return }
                if replacingAccount {
                    dropAccount()
                    wipe()
                }
                await enter(made)
                let again = afterRenewal
                afterRenewal = nil
                again?()
            } catch {
                if Task.isCancelled { return }
                if let error = error as? SignInError, case .renewalNotPossible = error {
                    return signIn(typed, replacingAccount: false, renewing: nil)
                }
                if renewing != nil, account != nil {
                    afterRenewal = nil
                    phase = .signedIn
                    if let error = error as? SignInError, case .cancelled = error {} else { show(.connector, problem(error)) }
                    return changed()
                }
                setup.checking = false
                setup.address = session.map { Self.shown($0.server.absoluteString) } ?? typed
                if let error = error as? SignInError, case .cancelled = error {} else if let session,
                          let at = Self.place(session.server.absoluteString),
                          let refusal = session.trust.takeRefusal(host: at.host, port: at.port) {
                    setup.certificate = Self.certificate(refusal)
                } else {
                    var found = Self.setupProblem(error)
                    // The system's check knows nothing of a certificate the user trusts: with one for
                    // this server it would call a server that is down untrusted.
                    let trusted = session.flatMap { Self.place($0.server.absoluteString) }
                        .map { trust.pin(host: $0.host, port: $0.port) != nil } ?? false
                    if found == .unreachable, !trusted, let better = await env.diagnose(typed) { found = better }
                    // Cancelled while asking: it stays cancelled.
                    if Task.isCancelled { return }
                    setup.problem = found
                }
                phase = .setup(setup)
                changed()
            }
        }
    }

    static func setupProblem(_ error: any Error) -> LiveSetupProblem {
        if let error = error as? ServerError {
            return error.message.contains("https") ? .insecure : .invalidAddress
        }
        switch error as? SignInError {
        case .unavailable: return .unreachable
        case .noPublicAPI: return .notCerea
        case .signInUnavailable: return .needsUpdate
        case .issuerMismatch: return .otherAddress
        case .refused: return .signInRefused
        case .timedOut: return .signInTimedOut
        case .differentAccount, .unknownKeptAccount: return .otherAccount
        case .storage: return .storage
        case .unsafeAddress, .serverRedirected: return .notCerea
        default: return .signInFailed
        }
    }

    private func stopSignIn() {
        signInTask?.cancel()
        listener?.cancel()
        listener = nil
    }

    // MARK: Certificates

    var trust: ServerTrust { ServerTrust.shared(directory: tokens.directory) }

    private static func place(_ server: String) -> Place? {
        guard let url = URL(string: server), let host = url.host else { return nil }
        return Place(host: host.lowercased(), port: url.port ?? (url.scheme == "http" ? 80 : 443))
    }

    private struct Place: Equatable { var host: String; var port: Int }

    private func forgetTrust(_ at: Place) { try? trust.forget(host: at.host, port: at.port) }

    private static func certificate(_ refusal: ServerTrust.Refusal) -> LiveCertificate {
        LiveCertificate(host: refusal.host, port: refusal.port, fingerprint: refusal.fingerprint, previous: refusal.previous,
                        fault: refusal.fault)
    }

    private func watch(_ session: SignInSession) {
        session.trust.observe { [weak self] refusal in
            Task { @MainActor in self?.refused(refusal) }
        }
    }

    /// The server signed in to showed a certificate that is not trusted.
    private func refused(_ refusal: ServerTrust.Refusal) {
        guard let account, phase == .signedIn, refusal.fingerprint != dismissedCertificate,
              let at = Self.place(account.session.server.absoluteString),
              at.host.lowercased() == refusal.host.lowercased(), at.port == refusal.port else { return }
        var setup = LiveSetup(address: accountInfo.server)
        setup.certificate = Self.certificate(refusal)
        phase = .setup(setup)
        account.stopStreams()
        changed()
    }

    /// The user looked at the fingerprint and chose to trust it.
    public func trustCertificate() {
        guard case .setup(var setup) = phase, let certificate = setup.certificate else { return }
        do {
            try trust.trust(host: certificate.host, port: certificate.port, fingerprint: certificate.fingerprint)
        } catch {
            setup.certificate = nil
            setup.problem = .storage
            phase = .setup(setup)
            return changed()
        }
        if let account, let at = Self.place(account.session.server.absoluteString), at.port == certificate.port,
           at.host.lowercased() == certificate.host.lowercased() {
            phase = .signedIn
            reload()
        } else {
            signIn(setup.address, replacingAccount: false, renewing: nil)
        }
    }

    // MARK: Leaving

    public func cancelSignIn() {
        stopSignIn()
        afterRenewal = nil
        if account != nil { phase = .signedIn }
        else if case .signingIn(let server) = phase { phase = .setup(LiveSetup(address: server)) }
        changed()
    }

    public func reopenSignIn() {
        if case .signingIn = phase, let browserURL { env.openBrowser(browserURL) }
    }

    /// "Change Server": the sign-in here is kept until another one is made.
    public func changeServer() {
        stopSignIn()
        changingServer = true
        phase = .setup(LiveSetup(address: accountInfo.server))
        changed()
    }

    /// Leaves the address screen, or gives up on an address being checked.
    public func cancelSetup() {
        stopSignIn()
        changingServer = false
        if case .setup(let setup) = phase, let certificate = setup.certificate { dismissedCertificate = certificate.fingerprint }
        if account != nil {
            phase = .signedIn
            account?.load()
        }
        else if case .setup(let setup) = phase { phase = .setup(LiveSetup(address: setup.address)) }
        else { phase = .setup(LiveSetup()) }
        changed()
    }

    public func signOut() {
        stopSignIn()
        guard let session = account?.session else { return }
        let address = accountInfo.server
        signOuts += 1
        dropAccount()
        env.preferences.set(nil, forKey: Key.signedIn)
        env.preferences.set(nil, forKey: Key.account)
        env.preferences.set(nil, forKey: Key.model)
        // Written before anything is waited for: a quit now is finished at the next start.
        env.preferences.set(session.server.absoluteString, forKey: Key.leaving)
        wipe()
        phase = .setup(LiveSetup(address: address))
        changed()
        Task { await finishSignOut(session.server.absoluteString, session) }
    }

    /// Ends the sign-in at a server moved away from.
    private func leave(_ old: String) async {
        await finishSignOut(old)
        // Signed out there: the trust in it has done its work, if the user chose to leave. A sign-out
        // to be tried again keeps it.
        guard env.preferences.string(Key.forgetting) == old, env.preferences.string(Key.leaving) != old else { return }
        env.preferences.set(nil, forKey: Key.forgetting)
        if let at = Self.place(old), let now = env.preferences.string(Key.server).flatMap(Self.place), now != at {
            forgetTrust(at)
        }
    }

    private func finishSignOut(_ server: String, _ held: SignInSession? = nil) async {
        var problem: LiveSetupProblem?
        do {
            let session = try held ?? env.session(server, tokens)
            watch(session)
            if try await session.signOut() == .removedHereOnly { problem = .removedHereOnly }
            if env.preferences.string(Key.leaving) == server { env.preferences.set(nil, forKey: Key.leaving) }
        } catch {
            problem = .signOutFailed
        }
        // Said on the address screen, where the sign-out ends.
        if let problem, case .setup(var setup) = phase, !setup.checking, setup.problem == nil, setup.certificate == nil {
            setup.problem = problem
            phase = .setup(setup)
            changed()
        }
    }

    /// What was kept on this device for the account that is left.
    private func wipe() {
        for folder in [env.downloads, env.pasted].compactMap({ $0 }) {
            try? FileManager.default.removeItem(atPath: folder)
        }
        env.forgetAccount()
    }

    private func dropAccount() {
        account?.close()
        account = nil
        accountInfo = LiveAccount()
        notice = nil
        reached = true
        feedLost = false
    }

    /// The server says the sign-in is over.
    func signInEnded() {
        guard let account else { return }
        let address = accountInfo.server
        let unsent = account.unsentTexts()
        if !unsent.isEmpty { env.returnUnsent(unsent) }
        dropAccount()
        env.preferences.set(nil, forKey: Key.signedIn)
        phase = .setup(LiveSetup(address: address, problem: .signInEnded))
        changed()
    }

    func renew(_ reauthentication: Reauthentication, then again: @escaping () -> Void) {
        guard let session = account?.session else { return }
        afterRenewal = again
        signIn(session.server.absoluteString, replacingAccount: false, renewing: reauthentication)
    }

    // MARK: Problems

    /// What went wrong, in the app's terms, after acting on what it means for the sign-in and the
    /// connection.
    @discardableResult
    func problem(_ error: any Error) -> LiveProblem {
        if let error = error as? SignInError {
            switch error {
            case .signInRequired, .notSignedIn:
                signInEnded()
                return .other
            case .unavailable:
                reached = false
                account?.retryLater()
                changed()
                return .offline
            default: return .other
            }
        }
        guard let error = error as? APIError else { return .other }
        switch error.code.known {
        case .model_gone: return .modelGone
        case .message_not_found: return .chatChanged
        case .reply_running: return .replyRunning
        case .body_too_large, .file_too_large: return .tooLarge
        case .unsupported_file_type, .unsupported_media_type: return .unsupportedFile
        case .rate_limited: return .rateLimited
        case .limit_reached: return .limitReached
        case .gone, .not_found: return .gone
        case .file_withheld: return .fileWithheld
        case .already_answered, .no_longer_waiting: return .alreadyAnswered
        default:
            if [502, 503, 504].contains(error.status) { return .offline }
            return error.detail.isEmpty ? .other : .server(error.detail)
        }
    }

    func succeeded() {
        if !reached { reached = true; changed() }
    }

    func show(_ what: LiveNotice.What, _ problem: LiveProblem) {
        noticeCount += 1
        notice = LiveNotice(id: noticeCount, what: what, problem: problem)
        changed()
    }

    public func dismissNotice() { notice = nil; changed() }

    // MARK: The system

    /// The app came to the front or left it.
    public func setActive(_ active: Bool) {
        appActive = active
        if active { account?.refreshShown() }
    }

    public func setNetwork(up: Bool) {
        guard up != networkUp else { return }
        networkUp = up
        // Asleep, the wake reconnects.
        if up, !suspended { retryNow() }
        changed()
    }

    /// Another network: the streams of the old one are dead.
    public func networkChanged() {
        guard !suspended else { return }
        account?.stopStreams()
        retryNow()
    }

    /// Before sleep: the streams are dropped rather than left to time out.
    public func suspend() {
        suspended = true
        account?.stopStreams()
    }

    public func resume() {
        guard suspended else { return }
        suspended = false
        retryNow()
    }

    public func reload() {
        dismissedCertificate = nil
        retryNow()
    }

    func retryNow() {
        reached = true
        account?.cancelRetry()
        // Not while the user is asked about the certificate.
        if case .setup(let setup) = phase, setup.certificate != nil { return changed() }
        account?.load()
        changed()
    }

    /// Whose data is shown; empty when nobody's.
    public var accountKey: String { account?.key ?? "" }

    // MARK: State

    public var state: LiveState {
        var out = LiveState()
        out.phase = phase
        if case .setup(var setup) = phase {
            setup.canReturn = account != nil
            out.phase = .setup(setup)
        }
        out.account = accountInfo
        out.connection = !networkUp || !reached ? .offline : feedLost ? .connecting : .online
        out.notice = notice
        guard let account else { return out }
        out.accountKey = account.key
        account.fill(&out)
        return out
    }
}
#endif
