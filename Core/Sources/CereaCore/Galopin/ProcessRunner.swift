// Foundation.Process does not exist on iOS or Mac Catalyst, which also build this package.
#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One child process with its output delivered line by line. stdin is closed (/dev/null): nothing
/// here can answer a question, so a command that asks one reads end of file.
public final class ChildProcess: @unchecked Sendable {
    public struct Exit: Equatable, Sendable {
        /// The exit status, or the signal number when `signalled`.
        public var code: Int32
        public var signalled: Bool
    }

    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lock = NSLock()
    private var exit: Exit?
    private var openStreams = 2
    private var delivered = false
    private let exited = DispatchSemaphore(value: 0)
    private let onLine: @Sendable (String) -> Void
    private let onExit: @Sendable (Exit) -> Void

    public init(executable: String, arguments: [String], environment: [String: String], directory: String? = nil,
                onLine: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Exit) -> Void = { _ in }) {
        self.onLine = onLine
        self.onExit = onExit
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    public func start() throws {
        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.lock.lock()
            self.exit = Exit(code: p.terminationStatus, signalled: p.terminationReason == .uncaughtSignal)
            self.lock.unlock()
            self.finishIfDone()
            // A grandchild that keeps the pipes open must not keep the exit from being reported.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.finishIfDone(force: true) }
        }
        do { try process.run() } catch {
            // Nothing will read them.
            for pipe in [outPipe, errPipe] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            throw error
        }
        read(outPipe.fileHandleForReading)
        read(errPipe.fileHandleForReading)
    }

    private func read(_ handle: FileHandle) {
        let thread = Thread {
            var splitter = LineSplitter()
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                splitter.feed(data).forEach(self.onLine)
            }
            splitter.finish().forEach(self.onLine)
            // Foundation does not close it by itself: without this every command leaves one open.
            try? handle.close()
            self.lock.lock()
            self.openStreams -= 1
            self.lock.unlock()
            self.finishIfDone()
        }
        thread.start()
    }

    private func finishIfDone(force: Bool = false) {
        lock.lock()
        guard let exit, !delivered, force || openStreams == 0 else { lock.unlock(); return }
        delivered = true
        lock.unlock()
        onExit(exit)
        exited.signal()
    }

    public var pid: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    public func terminate() { if process.isRunning { kill(process.processIdentifier, SIGTERM) } }
    public func forceKill() { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

    /// Waits for the exit (and the output before it). Nil when it is still running after `timeout`.
    public func wait(timeout: TimeInterval) -> Exit? {
        if exited.wait(timeout: .now() + timeout) == .timedOut { return nil }
        exited.signal()
        lock.lock(); defer { lock.unlock() }
        return exit
    }

    /// SIGTERM, then SIGKILL after `grace`. True when SIGKILL was needed.
    @discardableResult
    public func stop(grace: TimeInterval = 5) -> Bool {
        terminate()
        if wait(timeout: grace) != nil { return false }
        forceKill()
        _ = wait(timeout: 5)
        return true
    }
}

/// A command run to its end, with a time limit.
public struct RunResult: Sendable {
    /// Nil when it could not start, was killed by a signal or ran out of time.
    public var code: Int32?
    public var output: String
    public var timedOut: Bool

    /// galopin's own reason: its last `error:` line, else the last thing it said.
    public var failureReason: String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let error = lines.last(where: { $0.hasPrefix("error: ") }) { return String(error.dropFirst(7)) }
        if let last = lines.last { return last }
        return timedOut ? "no answer in time" : "exit \(code.map(String.init) ?? "by signal")"
    }
}

public enum Command {
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); if lines.count > 5000 { lines.removeFirst(1000) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
    }

    /// Blocks the calling thread: call it off the main thread. `onStart` hands out the process so
    /// that it can be stopped from outside.
    public static func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
                           onStart: (ChildProcess) -> Void = { _ in },
                           onLine: @escaping @Sendable (String) -> Void = { _ in }) -> RunResult {
        let collector = Collector()
        let child = ChildProcess(executable: executable, arguments: arguments, environment: environment,
                                 onLine: { collector.add($0); onLine($0) })
        do { try child.start() } catch { return RunResult(code: nil, output: "error: \(error.localizedDescription)", timedOut: false) }
        onStart(child)
        var exit = child.wait(timeout: timeout)
        let timedOut = exit == nil
        if timedOut { child.stop(grace: 3); exit = nil }
        return RunResult(code: exit.flatMap { $0.signalled ? nil : $0.code }, output: collector.text, timedOut: timedOut)
    }
}
#endif
