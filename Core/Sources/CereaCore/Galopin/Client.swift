#if os(macOS) || os(Linux)
import Foundation

/// The app's galopin: the stable copy, its own directory, one-shot commands, enrolment and the
/// supervised `run`. Every command gets `--creds` of the app's own directory.
///
/// Stop and quit can come at any moment from another thread. Each bumps `generation`; work that
/// was asked for under an older one does nothing, and the supervisor is published and started (or
/// stopped) while `lifecycle` is held, so there is never a second one nobody can stop.
public final class GalopinClient: @unchecked Sendable {
    public let executable: String
    public let home: GalopinHome
    public let environment: [String: String]
    private let onLine: @Sendable (String) -> Void
    private let lock = NSLock()
    /// Held while a supervisor is started or stopped. `onState` and `onLine` must not call back
    /// into `startRun` or `stopRun`.
    private let lifecycle = NSLock()
    private var supervisor: GalopinSupervisor?
    private var lastStart: Start?
    private var commands: [(child: ChildProcess, install: Bool)] = []
    /// Stops and quits so far.
    private var generation = 0
    private var closed = false

    private struct Start {
        var server: Pairing.Server?
        var timing: GalopinSupervisor.Timing
        var onState: @Sendable (GalopinSupervisor.State) -> Void
        var mayRestart: @Sendable () -> Bool
    }

    /// What the user wanted when it was read: passed on so that a Stop pressed meanwhile is kept.
    public struct Intent: Equatable, Sendable { fileprivate let generation: Int }

    public var intent: Intent { lock.lock(); defer { lock.unlock() }; return Intent(generation: generation) }

    public init(executable: String, home: GalopinHome, environment: [String: String],
                onLine: @escaping @Sendable (String) -> Void = { _ in }) {
        self.executable = executable; self.home = home; self.environment = environment; self.onLine = onLine
    }

    /// Runs a command to the end, streaming its lines. Blocks: call it off the main thread.
    @discardableResult
    public func exec(_ args: [String], timeout: TimeInterval, extraEnvironment: [String: String] = [:],
                     onLine extra: @escaping @Sendable (String) -> Void = { _ in }) -> RunResult {
        execute(args, timeout: timeout, extraEnvironment: extraEnvironment, onLine: extra)
    }

    private static let stoppedResult = RunResult(code: nil, output: "error: stopped", timedOut: false)

    /// `since`: the command is an engine install asked for under that generation, ended by any
    /// later Stop.
    private func execute(_ args: [String], since: Int? = nil, timeout: TimeInterval,
                         extraEnvironment: [String: String] = [:], onStart: (ChildProcess) -> Void = { _ in },
                         onLine extra: @escaping @Sendable (String) -> Void = { _ in }) -> RunResult {
        if isStale(since) { return Self.stoppedResult }
        let full = GalopinArguments.withCredentials(args, home.credentialsFile)
        onLine("$ galopin " + args.joined(separator: " "))
        let env = environment.merging(extraEnvironment) { _, new in new }
        var child: ChildProcess?
        let log = onLine
        let result = Command.run(executable: executable, arguments: full, environment: env, timeout: timeout,
                                 onStart: { c in
                                     child = c
                                     // Stop or quit came while it was being started.
                                     if !self.track(c, since: since) { c.stop(grace: 3) }
                                     onStart(c)
                                 },
                                 onLine: { log($0); extra($0) })
        lock.lock(); commands.removeAll { $0.child === child }; lock.unlock()
        return isStale(since) ? Self.stoppedResult : result
    }

    private func isStale(_ since: Int?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return closed || (since != nil && since != generation)
    }

    private func track(_ child: ChildProcess, since: Int?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        commands.append((child, since != nil))
        return !(closed || (since != nil && since != generation))
    }

    public func version() -> String? {
        let r = exec(["version"], timeout: 30)
        return r.code == 0 ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    public func pairing(with server: Pairing.Server) -> Pairing {
        Pairing.check(credentialsFile: home.credentialsFile, server: server)
    }

    /// Starts the MCP server of one mcp.json entry, lists its tools and stops it. Needs no server.
    public func testConnector(_ name: String = ConnectorsFile.name, timeout: TimeInterval = 240) -> RunResult {
        exec(["connectors", "test", name], timeout: timeout)
    }

    public enum EnrollResult: Equatable, Sendable {
        case ok
        case failed(String)
    }

    private static let stoppedEnrolment = EnrollResult.failed("The pairing was stopped.")

    /// Enrols connectors-only, or as a coding-agent computer after installing the engine it names
    /// (when that fails nothing is enrolled, and a galopin that is running keeps running). The
    /// galopin of an earlier pairing is stopped for the enrolment and started again when it fails.
    /// The sign-in page is not opened by galopin: `openSignIn` gets its address, only when it is on
    /// the server's identity provider; any other address ends the command. A pairing with another
    /// server is never overwritten.
    ///
    /// Pass `since`, and the same value to `startRun`, so that a Stop pressed meanwhile is kept.
    public func enroll(server: Pairing.Server, options: GalopinArguments.PairOptions, userHome: String,
                       replace: Bool = false, timeout: TimeInterval = 600, since: Intent? = nil,
                       openSignIn: @escaping @Sendable (URL) -> Void) -> EnrollResult {
        if case .other(let address) = pairing(with: server) {
            return .failed("This computer is paired with \(address), not this server: not overwritten.")
        }
        let asked = since ?? intent
        if options.agent, let engine = options.engine, GalopinArguments.ownEngines.contains(engine) {
            let r = execute(GalopinArguments.engineInstall(engine), since: asked.generation, timeout: 1800)
            if isStale(asked.generation) { return Self.stoppedEnrolment }
            if r.code != 0 { return .failed("\(engine) could not be installed: \(r.failureReason)") }
        }
        // Enrolling under a running galopin is refused by its instance lock.
        let previous = stopSupervisor()
        var opts = options
        opts.flow = .loopback
        let provider = server.identityProvider
        let log = onLine
        let signIn = SignIn()
        let r = execute(GalopinArguments.enroll(address: server.address, options: opts, replace: replace, home: userHome,
                                                issuer: server.issuer, clientID: server.clientID, gateway: server.gateway),
                        timeout: timeout, extraEnvironment: ["GALOPIN_NO_BROWSER": "1"],
                        onStart: { signIn.started($0) }) { line in
            guard line.hasPrefix("authorize-url: ") else { return }
            // Only the first address counts.
            guard signIn.first() else { return }
            if let url = ServerProbe.signInURL(line: line, identityProvider: provider) {
                openSignIn(url)
            } else {
                log("The sign-in address is not on this server's sign-in provider: not opened.")
                signIn.refuse()
            }
        }
        if r.code == 0, !signIn.refused { return .ok }
        if let previous {
            _ = start(server: previous.server, timing: previous.timing, onState: previous.onState, since: asked,
                      installEngine: false, mayRestart: previous.mayRestart)
        }
        if signIn.refused { return .failed("The sign-in address was not on this server's sign-in provider.") }
        return .failed(r.failureReason)
    }

    /// The first sign-in address of one enrolment, and ending the command when it is refused. The
    /// line can arrive before the process is handed over, and on the thread the process's exit
    /// waits for, so it is stopped from another.
    private final class SignIn: @unchecked Sendable {
        private let lock = NSLock()
        private var child: ChildProcess?
        private var seen = false
        private var no = false

        var refused: Bool { lock.lock(); defer { lock.unlock() }; return no }

        func first() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if seen { return false }
            seen = true
            return true
        }

        func started(_ process: ChildProcess) {
            lock.lock(); child = process; let stop = no; lock.unlock()
            if stop { end(process) }
        }

        func refuse() {
            lock.lock(); no = true; let process = child; lock.unlock()
            if let process { end(process) }
        }

        private func end(_ process: ChildProcess) {
            DispatchQueue.global().async { process.stop(grace: 3) }
        }
    }

    /// The goose or Vibe this pairing runs; nil for opencode, connectors only or no pairing.
    public var pairedEngine: String? {
        guard let c = Pairing.Credentials.read(home.credentialsFile), c.mode != "connectors", let engine = c.engine,
              GalopinArguments.ownEngines.contains(engine) else { return nil }
        return engine
    }

    /// Keeps `galopin run` going. A goose or Vibe pairing has its engine checked first (an app
    /// update can pin a newer one). Refuses another server's pairing. Blocks while installing.
    /// Does nothing after quit, or when Stop was pressed after `since` (by default, now).
    /// False when galopin was not started for one of these reasons.
    /// `once`: environment for the first process only, such as a pairing code.
    @discardableResult
    public func startRun(server: Pairing.Server? = nil, timing: GalopinSupervisor.Timing = .init(),
                         onState: @escaping @Sendable (GalopinSupervisor.State) -> Void = { _ in },
                         since: Intent? = nil, once: [String: String] = [:],
                         mayRestart: @escaping @Sendable () -> Bool = { true }) -> Bool {
        start(server: server, timing: timing, onState: onState, since: since, installEngine: true, once: once,
              mayRestart: mayRestart)
    }

    /// `installEngine` false: a galopin that was running is started again, with the engine it had.
    private func start(server: Pairing.Server?, timing: GalopinSupervisor.Timing,
                       onState: @escaping @Sendable (GalopinSupervisor.State) -> Void,
                       since: Intent?, installEngine: Bool, once: [String: String] = [:],
                       mayRestart: @escaping @Sendable () -> Bool) -> Bool {
        if let server, case .other(let address) = pairing(with: server) {
            onLine("Not starting the connection: this computer is paired with \(address), not this server.")
            return false
        }
        let asked = (since ?? intent).generation
        if isStale(asked) { return false }
        if installEngine, run == nil, let engine = pairedEngine {
            // A failure (offline, say) starts galopin all the same: an older copy still works.
            let r = execute(GalopinArguments.engineInstall(engine), since: asked, timeout: 1800)
            if isStale(asked) { return false }
            if r.code != 0 { onLine("\(engine) could not be installed: \(r.failureReason)") }
        }
        lifecycle.lock(); defer { lifecycle.unlock() }
        lock.lock()
        // Stopped while the engine was being installed.
        if closed || asked != generation { lock.unlock(); return false }
        let target = supervisor ?? GalopinSupervisor(
            executable: executable, arguments: GalopinArguments.withCredentials(["run"], home.credentialsFile),
            environment: environment, once: once, timing: timing, onLine: onLine, onState: onState, mayRestart: mayRestart)
        if supervisor == nil {
            supervisor = target
            lastStart = Start(server: server, timing: timing, onState: onState, mayRestart: mayRestart)
        }
        lock.unlock()
        target.start()
        return true
    }

    public var run: GalopinSupervisor? { lock.lock(); defer { lock.unlock() }; return supervisor }

    /// Stops the supervised run and ends an engine install under way.
    public func stopRun() {
        lock.lock()
        generation += 1
        let installs = commands.filter(\.install).map(\.child)
        lock.unlock()
        installs.forEach { $0.terminate() }
        _ = stopSupervisor()
        installs.forEach { $0.stop(grace: 3) }
    }

    /// Stops the supervisor and returns how to start it again, if it was running or about to.
    private func stopSupervisor() -> Start? {
        lifecycle.lock(); defer { lifecycle.unlock() }
        lock.lock(); let s = supervisor; supervisor = nil; let start = lastStart; lock.unlock()
        guard let s else { return nil }
        let state = s.state
        s.stop()
        return state == .stopped || state == .gaveUp ? nil : start
    }

    /// `shutdown` was called: nothing runs or starts any more.
    public var isShutDown: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// As `shutdown`, for the main thread: it counts as shut down at once, and the commands are ended
    /// on another one, under `group`.
    public func shutdown(in group: DispatchGroup) {
        lock.lock(); closed = true; generation += 1; lock.unlock()
        DispatchQueue.global().async(group: group) { self.shutdown() }
    }

    /// For quit: ends the commands under way and the supervised run, and waits for them. Nothing is
    /// started afterwards. At most about 20 seconds: all are signalled at once.
    public func shutdown() {
        lock.lock()
        closed = true
        generation += 1
        let running = commands.map(\.child)
        lock.unlock()
        running.forEach { $0.terminate() }
        let supervised = DispatchGroup()
        DispatchQueue.global().async(group: supervised) { _ = self.stopSupervisor() }
        let deadline = Date().addingTimeInterval(3)
        for child in running where child.wait(timeout: max(0, deadline.timeIntervalSinceNow)) == nil {
            child.stop(grace: 0)
        }
        supervised.wait()
    }

    /// Other `galopin run`/`serve` processes of this user (the Electron app's, a terminal's). Their
    /// pairings are their own; this app only reports them.
    public func otherGalopins() -> [ProcessScan.Row] {
        let env = environment.merging(["LC_ALL": "C", "LANG": "C"]) { _, new in new }
        let r = Command.run(executable: "/bin/ps", arguments: ProcessScan.psArguments, environment: env, timeout: 5)
        guard r.code == 0 else { return [] }
        let own = run?.pid.map { [$0] } ?? []
        return ProcessScan.otherGalopins(ProcessScan.parse(r.output), excluding: own, uid: getuid())
    }
}
#endif
