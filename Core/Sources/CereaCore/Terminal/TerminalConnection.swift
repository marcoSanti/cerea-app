#if os(macOS) || os(Linux)
import Foundation
import Observation

/// One terminal on screen: its connection, which comes back by itself where it can, and what it
/// shows. Closing it leaves the shell running.
@MainActor
@Observable
public final class TerminalConnection {
    public enum State: Equatable, Sendable {
        case idle, connecting, live, computerOffline
        case exited(Int)
        /// The computer no longer has it, as after its program there restarted.
        case gone
        case failed(Failure)
    }
    public enum Failure: Equatable, Sendable {
        case signIn
        /// Too many terminals are open.
        case limit
        case refused
        case problem(CodeProblem)
    }

    public private(set) var state = State.idle
    /// Grows with every change of `screen`, for the view to draw again.
    public private(set) var version = 0
    /// Output was lost: what shows can be wrong until the program draws again.
    public private(set) var gap = false
    @ObservationIgnored public private(set) var screen: TerminalScreen

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let dialer: any TerminalDialer
    @ObservationIgnored public let computer: String
    @ObservationIgnored public let terminal: String
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var socket: (any TerminalSocket)?
    @ObservationIgnored private var outbox: AsyncStream<TerminalMessage>.Continuation?
    @ObservationIgnored private var writer: Task<Void, Never>?
    /// The offset of the next byte of output.
    @ObservationIgnored private var next: UInt64?
    @ObservationIgnored private var acknowledged: UInt64 = 0
    @ObservationIgnored private let pause: @Sendable (Double) async -> Void
    @ObservationIgnored private let now: @Sendable () -> Double
    /// After a reset the output is replayed, with the questions programs asked long ago: they are
    /// not answered. True until it is over.
    @ObservationIgnored private var replaying = false
    /// When the last of the replay came; nil until its first output, however long that takes.
    @ObservationIgnored private var replayed: Double?
    /// A terminal this app has just made: nothing in its first replay was asked before, so the
    /// programs there are waiting for the answers (a shell asks some before its first prompt).
    @ObservationIgnored private var fresh: Bool
    /// Output that pauses this long is not the replay any more.
    static let replayQuiet = 2.0

    /// An acknowledgement goes about this often; without them the output stops.
    static let ackEvery: UInt64 = 64 * 1024

    public init(_ context: PageContext, computer: String, terminal: String, columns: Int = 80, rows: Int = 24,
                fresh: Bool = false, dialer: (any TerminalDialer)? = nil,
                pause: (@Sendable (Double) async -> Void)? = nil,
                now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.context = context
        self.computer = computer
        self.terminal = terminal
        self.fresh = fresh
        self.dialer = dialer ?? SystemTerminalDialer(trust: context.client.session.trust)
        self.pause = pause ?? { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        self.now = now
        screen = TerminalScreen(columns: columns, rows: rows)
    }

    /// There is no shell to follow any more.
    private var over: Bool {
        switch state {
        case .exited, .gone: true
        default: false
        }
    }

    public func connect() {
        if over { return }
        guard run == nil else { return }
        state = .connecting
        run = Task { [weak self] in await self?.follow() }
    }

    public func close() {
        run?.cancel()
        run = nil
        drop()
        if over { return }
        state = .idle
    }

    private func drop() {
        outbox?.finish()
        outbox = nil
        writer?.cancel()
        writer = nil
        socket?.close()
        socket = nil
    }

    private enum Ending {
        case stop
        case again(wait: Bool)
    }

    private func follow() async {
        var attempts = 0
        while !Task.isCancelled && !context.closed {
            let ending: Ending
            var heard = false
            let client = context.client, computer = computer, terminal = terminal
            switch await context.code({ try await client.terminalTicket(computer: computer, terminal: terminal) }) {
            case nil: return
            case .failure(let problem):
                switch problem {
                case .computerOffline: state = .computerOffline; ending = .again(wait: true)
                case .offline, .unsure: state = .connecting; ending = .again(wait: true)
                case .notFound: state = .gone; ending = .stop
                case .signIn: state = .failed(.signIn); ending = .stop
                default: state = .failed(.problem(problem)); ending = .stop
                }
            case .success(let ticket):
                guard let url = try? await client.terminalSocket(ticket: ticket, from: next) else {
                    state = .failed(.refused)
                    ending = .stop
                    break
                }
                state = .connecting
                let socket = await dialer.open(url)
                if Task.isCancelled { socket.close(); return }
                start(socket)
                (ending, heard) = await read(socket, attempts: attempts)
                if Task.isCancelled { return }
                drop()
            }
            if heard { attempts = 0 }
            switch ending {
            case .stop: run = nil; return
            case .again(let wait):
                if wait {
                    attempts += 1
                    await pause(min(0.5 * Double(1 << min(attempts - 1, 5)), 15))
                }
            }
        }
        run = nil
    }

    private func start(_ socket: any TerminalSocket) {
        self.socket = socket
        let (stream, continuation) = AsyncStream<TerminalMessage>.makeStream()
        outbox = continuation
        // One writer, so that what is typed arrives in its order.
        writer = Task { [weak self] in
            for await message in stream {
                do { try await socket.send(message) } catch { return }
                self?.opened()
            }
        }
        // As the web does when its socket opens: this view is the one in use.
        sendSize(claim: true)
    }

    /// Something went out, so the socket is open. A shell that is idle says nothing of its own.
    private func opened() {
        if !Task.isCancelled, state == .connecting { state = .live }
    }

    private func read(_ socket: any TerminalSocket, attempts: Int) async -> (Ending, heard: Bool) {
        var heard = false
        while true {
            do {
                let message = try await socket.receive()
                if Task.isCancelled { return (.stop, heard) }
                if !heard {
                    heard = true
                    if state != .computerOffline { state = .live }
                    // Sent again now that the computer answers: this view is the one in use.
                    sendSize(claim: true)
                }
                switch message {
                case .bytes(let data):
                    guard let frame = TerminalFrame.output(data) else { continue }
                    output(frame.offset, frame.payload)
                case .text(let text):
                    if let ending = event(text) { return (ending, heard) }
                }
            } catch let closed as TerminalClosed {
                return (ending(closed, attempts: attempts), heard)
            } catch {
                return (Task.isCancelled ? .stop : .again(wait: true), heard)
            }
        }
    }

    private func ending(_ closed: TerminalClosed, attempts: Int) -> Ending {
        if closed.code == 4408 { state = .connecting; return .again(wait: false) }
        if closed.code == 4403 {
            state = .failed(closed.reason == "reauth_required" ? .signIn : .refused)
            return .stop
        }
        switch closed.status {
        case 429: state = .failed(.limit); return .stop
        case 403: state = .failed(.refused); return .stop
        // A ticket works once and for a short time: another is fetched, but not for ever.
        case 401 where attempts >= 3: state = .failed(.refused); return .stop
        default: state = .connecting; return .again(wait: true)
        }
    }

    private func output(_ offset: UInt64, _ payload: [UInt8]) {
        var payload = payload[...]
        if let next {
            if offset > next { gap = true }
            // What was already written is not written twice.
            if offset < next { payload = payload.dropFirst(Int(min(next - offset, UInt64(payload.count)))) }
        } else {
            acknowledged = offset
        }
        let end = offset &+ UInt64(payload.count) &+ UInt64(payload.startIndex)
        next = max(next ?? 0, end)
        guard !payload.isEmpty else { return }
        screen.feed(payload)
        version += 1
        if replaying {
            let at = now()
            if let last = replayed, at - last > Self.replayQuiet { replaying = false }
            replayed = at
        }
        let replies = screen.takeReplies()
        if !replies.isEmpty, !replaying { write(replies) }
        if let next, next >= acknowledged + Self.ackEvery {
            acknowledged = next
            outbox?.yield(.bytes(TerminalFrame.make(kind: 3, offset: next, payload: [])))
        }
    }

    private func event(_ text: String) -> Ending? {
        struct Event: Decodable { var t: String; var code: Int?; var prelude: String? }
        guard let event = try? JSONDecoder().decode(Event.self, from: Data(text.utf8)) else { return nil }
        switch event.t {
        case "reset":
            screen.reset()
            if let prelude = event.prelude.flatMap({ Data(base64Encoded: $0) }) { screen.feed(prelude) }
            _ = screen.takeReplies()
            replaying = !fresh
            replayed = nil
            fresh = false
            next = nil
            gap = false
            version += 1
        case "exit":
            state = .exited(event.code ?? 0)
            return .stop
        case "machine-offline": state = .computerOffline
        case "machine-online":
            state = .live
            sendSize(claim: true)
        default: break
        }
        return nil
    }

    private func write(_ bytes: [UInt8]) {
        var rest = bytes[...]
        while !rest.isEmpty {
            let piece = rest.prefix(TerminalFrame.inputLimit)
            rest = rest.dropFirst(piece.count)
            outbox?.yield(.bytes(TerminalFrame.make(kind: 2, offset: 0, payload: Array(piece))))
        }
    }

    /// What the user typed. Dropped while there is no connection.
    public func type(_ bytes: [UInt8]) {
        guard state == .live || state == .connecting, !bytes.isEmpty else { return }
        replaying = false
        write(bytes)
    }

    public func paste(_ text: String) { type(screen.paste(text)) }

    public func resize(columns: Int, rows: Int) {
        let before = (screen.columns, screen.rows)
        screen.resize(columns: columns, rows: rows)
        guard before != (screen.columns, screen.rows) else { return }
        version += 1
        sendSize(claim: true)
    }

    private func sendSize(claim: Bool) {
        outbox?.yield(.text("{\"t\":\"resize\",\"cols\":\(screen.columns),\"rows\":\(screen.rows),\"claim\":\(claim)}"))
    }
}

/// The terminals of one folder.
@MainActor
@Observable
public final class TerminalsModel {
    public private(set) var terminals: [CodeTerminal] = []
    public private(set) var phase = CodePhase.loading
    public private(set) var problem: CodeProblem?
    public private(set) var busy = false
    public var current: String?

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String
    @ObservationIgnored public let folder: String
    @ObservationIgnored private var connections: [String: TerminalConnection] = [:]
    @ObservationIgnored private let dialer: (any TerminalDialer)?
    /// Made here and not yet shown.
    @ObservationIgnored private var made: Set<String> = []

    public init(_ context: PageContext, computer: String, folder: String, dialer: (any TerminalDialer)? = nil) {
        self.context = context; self.computer = computer; self.folder = folder; self.dialer = dialer
    }

    public func connection(_ id: String) -> TerminalConnection {
        if let kept = connections[id] { return kept }
        let connection = TerminalConnection(context, computer: computer, terminal: id,
                                            fresh: self.made.remove(id) != nil, dialer: dialer)
        connections[id] = connection
        return connection
    }

    public func load() async {
        let client = context.client, computer = computer, folder = folder
        switch await context.code({ try await client.terminals(computer: computer, workspace: folder) }) {
        case .success(let found):
            terminals = found
            phase = .ready
            problem = nil
            if current == nil || !found.contains(where: { $0.id == current }) { current = found.first?.id }
            for (id, connection) in connections where !found.contains(where: { $0.id == id }) {
                connection.close()
                connections[id] = nil
            }
        case .failure(let failed): if phase != .ready { phase = .failed(failed) } else { problem = failed }
        case nil: return
        }
    }

    public func open(columns: Int = 80, rows: Int = 24) async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        let client = context.client, computer = computer, folder = folder
        switch await context.code({
            try await client.startTerminal(computer: computer, workspace: folder, columns: columns, rows: rows)
        }) {
        case .success(let made):
            self.made.insert(made.id)
            terminals.append(made)
            current = made.id
            phase = .ready
        case .failure(let failed):
            // It may be there.
            if failed == .unsure { await load() }
            problem = failed
        case nil: return
        }
    }

    public func rename(_ id: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let client = context.client, computer = computer
        switch await context.code({ try await client.renameTerminal(computer: computer, terminal: id, to: name) }) {
        case .success: await load()
        case .failure(let failed): problem = failed
        case nil: return
        }
    }

    /// Ends the shell, or takes one that has ended off the list.
    public func end(_ id: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let client = context.client, computer = computer
        switch await context.code({ try await client.endTerminal(computer: computer, terminal: id) }) {
        case .success:
            connections[id]?.close()
            connections[id] = nil
            terminals.removeAll { $0.id == id }
            if current == id { current = terminals.first?.id }
        case .failure(let failed):
            if failed == .unsure || failed == .notFound { await load() } else { problem = failed }
        case nil: return
        }
    }

    /// The screens stop following; the shells go on.
    public func disconnect() {
        for connection in connections.values { connection.close() }
    }
}
#endif
