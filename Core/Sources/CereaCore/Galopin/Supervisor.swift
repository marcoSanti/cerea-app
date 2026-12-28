#if os(macOS) || os(Linux)
import Foundation

/// Keeps `galopin run` going: restarted with a growing delay when it stops, unless it fails at once
/// three times in a row. Stop sends SIGTERM, then SIGKILL. Port of the supervisor in Cerea's
/// desktop/src/main/galopin.ts.
public final class GalopinSupervisor: @unchecked Sendable {
    /// galopin's exit status (EX_CONFIG) for a computer removed or revoked on the server: no
    /// restart can help.
    public static let revokedExit: Int32 = 78

    /// Written at each start and restart.
    static let startLine = "$ galopin run"

    public struct Timing: Sendable {
        /// A run shorter than this counts as a strike.
        public var quickExit: TimeInterval
        /// The restart waits `retryBase * (strikes + 1)`.
        public var retryBase: TimeInterval
        public var stopGrace: TimeInterval
        public var maxStrikes: Int
        public init(quickExit: TimeInterval = 5, retryBase: TimeInterval = 2, stopGrace: TimeInterval = 5, maxStrikes: Int = 3) {
            self.quickExit = quickExit; self.retryBase = retryBase; self.stopGrace = stopGrace; self.maxStrikes = maxStrikes
        }
    }

    public enum State: Equatable, Sendable {
        case stopped
        case running(pid: Int32)
        case waitingToRestart
        case gaveUp
    }

    private let executable: String
    private let arguments: [String]
    private let environment: [String: String]
    /// Given to the first process only, never to a restarted one.
    private var once: [String: String]
    private let timing: Timing
    private let onLine: @Sendable (String) -> Void
    private let onState: @Sendable (State) -> Void
    private let mayRestart: @Sendable () -> Bool
    private let queue = DispatchQueue(label: "org.cerea.galopin.supervisor")

    private var child: ChildProcess?
    private var wantRunning = false
    private var strikes = 0
    private var startedAt = Date()
    private var retry: DispatchWorkItem?
    private var current: State = .stopped
    private var holder: Int32?
    private var refused = false
    private var revoked = false
    private var held = false
    private var generation = 0
    private var spawnCount = 0

    public init(executable: String, arguments: [String], environment: [String: String], once: [String: String] = [:],
                timing: Timing = Timing(),
                onLine: @escaping @Sendable (String) -> Void = { _ in }, onState: @escaping @Sendable (State) -> Void = { _ in },
                mayRestart: @escaping @Sendable () -> Bool = { true }) {
        self.mayRestart = mayRestart
        self.executable = executable; self.arguments = arguments; self.environment = environment; self.once = once
        self.timing = timing; self.onLine = onLine; self.onState = onState
    }

    public var state: State { queue.sync { current } }
    public var pid: Int32? { queue.sync { child?.isRunning == true ? child?.pid : nil } }
    /// The PID named by galopin's lock refusal, when another copy holds this pairing.
    public var lockHolder: Int32? { queue.sync { holder } }
    /// galopin refused to run because another copy holds this pairing, whether or not it named it.
    public var lockRefused: Bool { queue.sync { refused } }
    /// `mayRestart` said no: whoever started it looks again first.
    public var heldBack: Bool { queue.sync { held } }
    /// It exited because this computer was removed or revoked.
    public var exitedRevoked: Bool { queue.sync { revoked } }
    /// How many times a process has been started since `init` (restarts included).
    public var starts: Int { queue.sync { spawnCount } }

    public func start() {
        queue.sync {
            if child != nil { return }
            retry?.cancel(); retry = nil
            wantRunning = true
            strikes = 0
            spawn()
        }
    }

    /// Blocks until the process has exited (SIGKILL after the grace period).
    public func stop() {
        let running: ChildProcess? = queue.sync {
            wantRunning = false
            retry?.cancel(); retry = nil
            let c = child
            if c == nil { set(.stopped) }
            return c
        }
        guard let running else { return }
        running.stop(grace: timing.stopGrace)
        queue.sync {
            if child === running { child = nil }
            set(.stopped)
        }
    }

    private func set(_ state: State) {
        guard state != current else { return }
        current = state
        onState(state)
    }

    private func spawn() {
        guard wantRunning, child == nil else { return }
        startedAt = Date()
        holder = nil
        refused = false
        revoked = false
        held = false
        generation += 1
        let mine = generation
        onLine(Self.startLine)
        let given = environment.merging(once) { _, new in new }
        once = [:]
        let next = ChildProcess(
            executable: executable, arguments: arguments, environment: given,
            onLine: { [weak self] line in self?.received(line) },
            onExit: { [weak self] exit in self?.queueExit(exit, generation: mine) })
        do {
            try next.start()
        } catch {
            onLine("The connection could not start: \(error.localizedDescription)")
            wantRunning = false
            set(.gaveUp)
            return
        }
        spawnCount += 1
        child = next
        set(.running(pid: next.pid))
    }

    private func received(_ line: String) {
        // Queued in line order, so the holder is known before the exit is handled.
        if LockHolder.refused(line: line) {
            let pid = LockHolder.pid(fromLine: line)
            queue.async {
                self.refused = true
                self.holder = pid
            }
        }
        onLine(line)
    }

    private func queueExit(_ exit: ChildProcess.Exit, generation: Int) {
        queue.async { self.exited(exit, generation: generation) }
    }

    private func exited(_ exit: ChildProcess.Exit, generation mine: Int) {
        guard mine == generation else { return }
        child = nil
        guard wantRunning else { set(.stopped); return }
        if !exit.signalled, exit.code == Self.revokedExit {
            revoked = true
            wantRunning = false
            set(.gaveUp)
            return
        }
        strikes = Date().timeIntervalSince(startedAt) < timing.quickExit ? strikes + 1 : 0
        if strikes >= timing.maxStrikes {
            wantRunning = false
            onLine("The connection stopped at once \(strikes) times (\(exit.signalled ? "signal" : "exit") \(exit.code)); not restarting.")
            set(.gaveUp)
            return
        }
        set(.waitingToRestart)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            guard self.wantRunning, self.mayRestart() else {
                self.held = self.wantRunning
                self.wantRunning = false
                if self.held { self.set(.gaveUp) }
                return
            }
            self.spawn()
        }
        retry = work
        queue.asyncAfter(deadline: .now() + timing.retryBase * Double(strikes + 1), execute: work)
    }
}
#endif
