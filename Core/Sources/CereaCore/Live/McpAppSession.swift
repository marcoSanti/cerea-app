import Foundation
import Observation

/// A call of a page that waits for the user's answer.
public struct McpAppAsk: Identifiable, Equatable, Sendable {
    public var id: Int
    public var tool: String
    /// The arguments that will be sent, to read, with nothing in them unseen.
    public var arguments: String
    /// All of them are there: a call whose arguments can't be shown whole can only be denied.
    public var whole = true
}

/// What went wrong in a page, as its own script and its logs told it.
public struct McpAppDiagnostic: Equatable, Sendable {
    public var kind: String
    public var message: String
    public var source: String
    public var line: Int

    public init(kind: String, message: String, source: String = "", line: Int = 0) {
        self.kind = kind; self.message = message; self.source = source; self.line = line
    }

    public var text: String {
        "[\(kind)] \(message)" + (source.isEmpty ? "" : " (\(source)\(line == 0 ? "" : ":\(line)"))")
    }
}

/// At most one suggested message in this long, for all pages of a chat.
public struct McpAppSuggestionGate: Sendable {
    public static let interval: TimeInterval = 10
    private var last: Date?
    public init() {}
    public mutating func allow(at now: Date) -> Bool {
        if let last, now.timeIntervalSince(last) < Self.interval { return false }
        last = now
        return true
    }
}

/// One app's page while it is shown: what it may ask of the host, and what it is told. The rules are
/// those of Cerea's McpAppFrame.svelte and docs/dev/public-api-artifacts.md. The page is untrusted.
@MainActor @Observable
public final class McpAppSession {
    public enum Phase: Equatable, Sendable {
        case loading, ready
        /// Gone, not allowed or too large: nothing is shown, and the tool's text stands.
        case unavailable
        /// It declares hosts the web view cannot be limited to.
        case unsealable
        /// Taken away: see `closedBy` for a page that ended by itself.
        case closed
    }

    public enum ClosedBy: Equatable, Sendable {
        /// The page left its document.
        case leaving
        /// It sent too much, or too often.
        case flooding
        /// It did not load, or what draws it ended.
        case stopping
    }

    public static let minHeight = 60.0, maxHeight = 720.0, initialHeight = 240.0
    private static let callsPerWindow = 20
    private static let callWindow: TimeInterval = 10
    private static let maxWaiting = 3
    private static let approvalDelay: TimeInterval = 0.5
    private static let gestureWindow: TimeInterval = 3
    private static let blockAfterExit: TimeInterval = 10
    private static let maxDiagnostics = 20
    private static let maxDiagnosticText = 300
    /// The most of a call's arguments that is drawn, in Unicode scalars.
    static let maxArgumentText = 20_000

    public let app: LiveApp
    public private(set) var phase = Phase.loading
    public private(set) var closedBy: ClosedBy?
    /// The web view's document; nil until it is ready.
    public private(set) var document: String?
    public private(set) var policy: SealedPolicy
    public private(set) var height = McpAppSession.initialHeight
    /// The page has said how tall it is.
    public private(set) var measured = false
    public private(set) var fullScreen = false
    public private(set) var asks: [McpAppAsk] = []
    /// The first question's buttons may be pressed: a moment after it appeared.
    public private(set) var armed = false
    /// The page's suggestion is shown above the message box.
    public private(set) var suggested = false
    public private(set) var diagnostics: [McpAppDiagnostic] = []
    /// A link the page wants opened, to be asked about.
    public private(set) var link: ExternalLink?
    /// A new one for every reload: the view makes a new web view.
    public private(set) var generation = 0

    /// Hands a message to the page.
    @ObservationIgnored public var post: (@MainActor (String) -> Void)?
    /// Shows a suggested message; false when it is refused.
    @ObservationIgnored public var suggest: (@MainActor (_ text: String, _ server: String) -> Bool)?
    /// The page ended by itself: its web view goes now, whether or not its card is on screen.
    @ObservationIgnored public var ended: (@MainActor () -> Void)?
    /// A call of the page now waits for the user.
    @ObservationIgnored public var asked: (@MainActor () -> Void)?

    @ObservationIgnored private let client: CereaClient
    @ObservationIgnored private let pacing: Pacing
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let timeZone: TimeZone

    @ObservationIgnored private var dark = false
    @ObservationIgnored private var width = 0.0
    @ObservationIgnored private var frame: (width: Double, height: Double)?
    @ObservationIgnored private var told: [String: JSONValue] = [:]
    @ObservationIgnored private var initializations = 0
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var lastInput = Date.distantPast
    /// Calls of the page that are not answered yet.
    @ObservationIgnored private var calls = 0
    @ObservationIgnored private var blockedUntil = Date.distantPast
    @ObservationIgnored private var coolUntil = Date.distantPast
    /// The input that a link was last asked about after: one click, one question.
    @ObservationIgnored private var linkInput = Date.distantPast
    @ObservationIgnored private var linkBlockedUntil = Date.distantPast
    @ObservationIgnored private var armings = 0
    @ObservationIgnored private var bucket = McpAppBucket(capacity: McpAppBucket.burst * 2, perSecond: McpAppBucket.perSecond)
    /// Messages are read off the main actor and handled in the order they came.
    @ObservationIgnored private var tickets = 0
    @ObservationIgnored private var serving = 0
    @ObservationIgnored private var turns: [Int: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var callTimes: [Date] = []
    @ObservationIgnored private var answers: [Int: CheckedContinuation<McpAppApprovalAnswer.Choice, Never>] = [:]
    @ObservationIgnored private var nextAsk = 0
    @ObservationIgnored private var busy = 0
    @ObservationIgnored private var slotWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var linkRequest: JSONValue?
    @ObservationIgnored private var reported = false
    @ObservationIgnored private var reportDue = false
    /// Counts the pages this session has shown: an answer to an earlier one is not posted.
    @ObservationIgnored private var round = 0

    public init(app: LiveApp, client: CereaClient, pacing: Pacing = .real,
                locale: Locale = .current, timeZone: TimeZone = .current) {
        self.app = app
        self.client = client
        self.pacing = pacing
        self.locale = locale
        self.timeZone = timeZone
        policy = McpAppDocument.policy(app.app, ownOrigins: [])
    }

    /// The origins the page may reach, to show the user.
    public var domains: [String] {
        var out: [String] = []
        for domain in policy.connectDomains + policy.resourceDomains + policy.frameDomains where !out.contains(domain) {
            out.append(domain)
        }
        return out
    }

    /// The page's app declares frames from other sites, which are not shown.
    public var framesLeftOut: Bool { app.app.network?.frames.isEmpty == false }

    /// A call of the page is under way.
    public var calling: Bool { calls > 0 }
    /// Closing it would lose what the user did in it, or a call under way.
    public var inUse: Bool { phase == .ready && (calling || lastInput > .distantPast) }

    public var hasProblem: Bool { diagnostics.contains { $0.kind != "log warning" } }
    public var diagnosticsText: String { diagnostics.map(\.text).joined(separator: "\n") }

    /// Reads the stored page, once.
    public func load() async {
        guard phase == .loading, document == nil else { return }
        guard let csp = app.app.contentSecurityPolicy, !csp.isEmpty,
              (app.app.size ?? 0) <= McpAppDocument.maxPageBytes else { phase = .unavailable; return }
        var own = [client.session.server.absoluteString]
        var stands = false
        #if DEBUG
        stands = client.stand != nil
        #endif
        if !stands, let base = try? await client.session.discovery().apiBase { own.append(base.absoluteString) }
        policy = McpAppDocument.policy(app.app, ownOrigins: own)
        // A wildcard cannot be put in WebKit's host list.
        guard policy.networkHostAllowList != nil else { phase = .unsealable; return }
        guard let data = try? await client.mcpAppPage(conversation: app.conversationID, app: app.app.id),
              data.count <= McpAppDocument.maxPageBytes, let html = String(data: data, encoding: .utf8) else {
            // Given up with its task, not refused: read again the next time.
            if phase == .loading, !Task.isCancelled { phase = .unavailable }
            return
        }
        guard phase == .loading else { return }
        document = McpAppDocument.wrapper(html, contentSecurityPolicy: csp)
        phase = .ready
    }

    // MARK: From the page

    /// What the relay script posted. Only `input` is taken from a frame other than the wrapper's.
    /// `generation`: that of the web view it came from; an earlier view's words are not taken.
    public func receive(_ text: String, mainFrame: Bool, generation: Int? = nil) async {
        guard phase == .ready, generation == nil || generation == self.generation else { return }
        guard text.utf8.count <= MCPAppBridge.maxMessageBytes, bucket.take(at: pacing.uptime()) else {
            return kill(.flooding)
        }
        let ticket = tickets
        tickets += 1
        let round = self.round
        let read = await Self.decode(text)
        while serving != ticket { await withCheckedContinuation { turns[ticket] = $0 } }
        serving += 1
        turns.removeValue(forKey: serving)?.resume()
        guard round == self.round, phase == .ready, let object = read else { return }
        if object["host"]?.string == "input" { lastInput = pacing.now(); return }
        guard mainFrame else { return }
        if object["host"]?.string == "navigated" { return kill(.leaving) }
        if object["host"]?.string == "flood" { return kill(.flooding) }
        if let diag = object["diag"]?.object {
            var line = 0
            if case .int(let n)? = diag["line"] { line = n }
            return add(McpAppDiagnostic(kind: diag["kind"]?.string ?? "", message: diag["message"]?.string ?? "",
                                        source: diag["source"]?.string ?? "", line: line))
        }
        guard let message = object["page"] else { return }
        await handle(MCPAppBridge.read(message))
    }

    nonisolated private static func decode(_ text: String) async -> [String: JSONValue]? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object
    }

    private func handle(_ request: MCPAppBridge.Request) async {
        switch request {
        case .initialize(let id, let version):
            // A document that begins a second time is not the page that was given.
            initializations += 1
            if initializations > 1 { return kill(.leaving) }
            told = context()
            post?(MCPAppBridge.initializeResult(id, version: version, context: told))
        case .initialized:
            if ready { return kill(.leaving) }
            guard initializations == 1 else { return }
            ready = true
            await sendToolData()
        case .ping(let id): post?(MCPAppBridge.result(id, .object([:])))
        case .callTool(let id, let name, let arguments): await call(id, name, arguments)
        case .message(let id, let text):
            guard let text, let suggest, suggest(text, app.app.server) else { return reply(id, refused: true) }
            suggested = true
            reply(id, refused: false)
        case .openLink(let id, let url):
            // Only just after the user's own input, one question at a time, and not right after "Cancel".
            let now = pacing.now()
            guard let target = ExternalLink(url), asks.isEmpty, linkRequest == nil, now >= linkBlockedUntil,
                  lastInput > linkInput, now.timeIntervalSince(lastInput) <= Self.gestureWindow else {
                return reply(id, refused: true)
            }
            linkInput = lastInput
            linkRequest = id
            link = target
        case .displayMode(let id, let mode):
            if !asks.isEmpty || linkRequest != nil {
                // Nothing moves while a question is open.
            } else if mode == "inline" {
                setFullScreen(false, byUser: false)
            } else if mode == "fullscreen" {
                // Never by itself: only just after the user's own input here, and not right after leaving.
                let now = pacing.now()
                if now.timeIntervalSince(lastInput) <= Self.gestureWindow, now >= blockedUntil { setFullScreen(true, byUser: false) }
            }
            post?(MCPAppBridge.result(id, .object(["mode": .string(fullScreen ? "fullscreen" : "inline")])))
        case .sizeChanged(let height):
            self.height = min(Self.maxHeight, max(Self.minHeight, height.rounded(.up)))
            measured = height <= Self.maxHeight
        case .log(let level, let text):
            if level == "error" || level == "warning" { add(McpAppDiagnostic(kind: "log " + level, message: text)) }
        case .refused(let id, let code, let message): post?(MCPAppBridge.failure(id, code: code, message: message))
        case .ignore: break
        }
    }

    private func reply(_ id: JSONValue, refused: Bool) {
        post?(MCPAppBridge.result(id, .object(refused ? ["isError": .bool(true)] : [:])))
    }

    // MARK: The tool's data and the host's context

    private func sendToolData() async {
        var input = app.input, result = app.result
        let round = self.round
        if app.truncated, let updates = try? await client.toolUpdates(conversation: app.conversationID, message: app.messageID) {
            var parameters: [String: JSONValue]?
            for tool in updates.compactMap(\.tool) where tool.uuid == app.callID {
                if let p = (tool.call ?? tool.result?.call)?.parameters, !p.isEmpty { parameters = p }
                if let whole = LiveApp(conversationID: app.conversationID, messageID: app.messageID, update: tool, parameters: parameters) {
                    input = whole.input
                    result = whole.result
                }
            }
        }
        guard round == self.round, phase == .ready else { return }
        pushContext()
        post?(MCPAppBridge.notification("ui/notifications/tool-input", ["arguments": .object(input)]))
        post?(MCPAppBridge.notification("ui/notifications/tool-result", result.object ?? [:]))
    }

    private func context() -> [String: JSONValue] {
        var dimensions: [String: JSONValue] = [:]
        if fullScreen, let frame {
            dimensions = ["width": .int(Int(frame.width)), "height": .int(Int(frame.height))]
        } else {
            dimensions["maxHeight"] = .int(Int(Self.maxHeight))
            if width > 0 { dimensions["width"] = .int(Int(width)) }
        }
        return [
            "theme": .string(dark ? "dark" : "light"),
            "styles": .object(["variables": .object(McpAppDocument.styleVariables.mapValues { .string($0) })]),
            "displayMode": .string(fullScreen ? "fullscreen" : "inline"),
            "availableDisplayModes": .array([.string("inline"), .string("fullscreen")]),
            "containerDimensions": .object(dimensions),
            "locale": .string(locale.identifier(.bcp47)),
            "timeZone": .string(timeZone.identifier),
            "userAgent": .string("Cerea"),
            "platform": .string("desktop"),
            "toolInfo": .object(["tool": .object(["name": .string(app.app.tool), "inputSchema": .object(["type": .string("object")])])]),
        ]
    }

    /// The page is sent only what changed.
    private func pushContext() {
        guard ready else { return }
        let now = context()
        let changed = now.filter { told[$0.key] != $0.value }
        guard !changed.isEmpty else { return }
        told = now
        post?(MCPAppBridge.notification("ui/notifications/host-context-changed", changed))
    }

    public func setTheme(dark: Bool) {
        self.dark = dark
        pushContext()
    }

    /// The size the page has on screen. A card with no size (hidden) tells the page nothing.
    public func setSize(width: Double, height: Double) {
        guard width > 0, height > 0 else { return }
        if fullScreen { frame = (width, height) } else { self.width = width }
        pushContext()
    }

    // MARK: Full screen

    public func setFullScreen(_ on: Bool, byUser: Bool) {
        guard fullScreen != on, !on || phase == .ready else { return }
        fullScreen = on
        if !on {
            frame = nil
            if byUser { blockedUntil = pacing.now().addingTimeInterval(Self.blockAfterExit) }
        }
        pushContext()
        // The buttons are elsewhere now.
        if !asks.isEmpty { arm() }
    }

    // MARK: Links

    /// The user's answer to the question about the page's link.
    public func linkAnswered(_ opened: Bool) {
        guard let id = linkRequest else { return }
        linkRequest = nil
        link = nil
        if !opened { linkBlockedUntil = pacing.now().addingTimeInterval(Self.blockAfterExit) }
        reply(id, refused: !opened)
        // A question under the one just closed: its buttons start over.
        if !asks.isEmpty { arm() }
    }

    // MARK: Calls

    private static func failed(_ text: String) -> JSONValue {
        .object(["isError": .bool(true), "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
    }

    // These texts go to the page, not to the user.
    private static let callFailed = "The call failed."
    private static let tooMany = "Too many calls are waiting for the user's answer."
    private static let deniedText = "The user denied this call."

    private func call(_ id: JSONValue, _ name: String, _ arguments: [String: JSONValue]) async {
        let round = self.round
        calls += 1
        defer { calls -= 1 }
        let now = pacing.now()
        callTimes.removeAll { now.timeIntervalSince($0) > Self.callWindow }
        let result: JSONValue
        if callTimes.count >= Self.callsPerWindow || now < coolUntil {
            result = Self.failed("This view is making calls too fast.")
        } else {
            callTimes.append(now)
            result = await forward(name, arguments, approval: nil, round: round)
        }
        guard round == self.round, phase == .ready else { return }
        post?(MCPAppBridge.result(id, result))
    }

    private func forward(_ name: String, _ arguments: [String: JSONValue], approval: McpAppApprovalAnswer?,
                         round: Int, retries: Int = 0) async -> JSONValue {
        // The page is gone: nothing more is run for it. A "deny" still goes, to free the server's place.
        if approval?.choice != .deny, round != self.round || phase != .ready { return Self.failed(Self.callFailed) }
        let answer: McpAppCallAnswer
        do {
            answer = try await client.callMcpAppTool(conversation: app.conversationID, connector: app.app.connector,
                                                     tool: name, arguments: arguments, approval: approval)
        } catch let error as APIError {
            // The server holds one question per chat: a second call waits for its turn.
            if error.code.known == .limit_reached, approval == nil {
                if retries >= Self.maxWaiting || asks.count + busy >= Self.maxWaiting { return Self.failed(Self.tooMany) }
                busy += 1
                if asks.isEmpty {
                    try? await pacing.sleep(0.4)
                } else {
                    await withCheckedContinuation { slotWaiters.append($0) }
                }
                busy -= 1
                return await forward(name, arguments, approval: nil, round: round, retries: retries + 1)
            }
            if error.code.known == .rate_limited {
                coolUntil = pacing.now().addingTimeInterval(min(error.retryAfter ?? 1, 3600))
            }
            return Self.failed(error.detail.isEmpty ? Self.callFailed : error.detail)
        } catch {
            return Self.failed(Self.callFailed)
        }
        if answer.status == "done", let done = answer.result {
            var out: [String: JSONValue] = ["content": .array(done.content ?? [])]
            if let structured = done.structuredContent { out["structuredContent"] = .object(structured) }
            if done.isError == true { out["isError"] = .bool(true) }
            return .object(out)
        }
        if answer.status == "approval_required", let asked = answer.approval, approval == nil {
            let choice: McpAppApprovalAnswer.Choice
            if round != self.round || phase != .ready {
                choice = .deny
            } else if asks.count >= Self.maxWaiting {
                return Self.failed(Self.tooMany)
            } else {
                choice = await ask(name, arguments)
            }
            let given = McpAppApprovalAnswer(id: asked.id, choice: choice)
            if choice == .deny {
                // Frees the server's one waiting place; what the page sees does not depend on it.
                _ = await forward(name, arguments, approval: given, round: round)
                return Self.failed(Self.deniedText)
            }
            return await forward(name, arguments, approval: given, round: round)
        }
        if answer.status == "denied" { return Self.failed(Self.deniedText) }
        return Self.failed(Self.callFailed)
    }

    private func ask(_ tool: String, _ arguments: [String: JSONValue]) async -> McpAppApprovalAnswer.Choice {
        nextAsk += 1
        let written = VisibleText.escaped(TranscriptBuilder.pretty(.object(arguments)), newlines: true)
        let shown = VisibleText.capped(written, scalars: Self.maxArgumentText)
        let entry = McpAppAsk(id: nextAsk, tool: VisibleText.escaped(tool), arguments: shown,
                              whole: shown.unicodeScalars.count == written.unicodeScalars.count)
        return await withCheckedContinuation { waiting in
            answers[entry.id] = waiting
            asks.append(entry)
            if asks.count == 1 { arm() }
            asked?()
        }
    }

    /// The buttons of the question in front do nothing for a moment after it appears.
    private func arm() {
        armed = false
        armings += 1
        let arming = armings
        guard !asks.isEmpty else { return }
        Task { @MainActor [weak self, pacing] in
            try? await pacing.sleep(Self.approvalDelay)
            guard let self, self.armings == arming, !self.asks.isEmpty else { return }
            self.armed = true
        }
    }

    /// The user's choice for a waiting call. Only a refusal is taken before the buttons are armed.
    public func answer(_ id: Int, _ choice: McpAppApprovalAnswer.Choice) {
        guard choice == .deny || (armed && asks.first?.id == id && asks.first?.whole == true),
              let waiting = answers.removeValue(forKey: id) else { return }
        let front = asks.first?.id
        asks.removeAll { $0.id == id }
        if asks.first?.id != front { arm() }
        if asks.isEmpty { freeSlot() }
        waiting.resume(returning: choice)
    }

    private func freeSlot() {
        let waiting = slotWaiters
        slotWaiters = []
        for one in waiting { one.resume() }
    }

    private func denyAll() {
        let waiting = answers
        answers = [:]
        asks = []
        armed = false
        for one in waiting.values { one.resume(returning: .deny) }
        freeSlot()
    }

    // MARK: Problems

    private func add(_ entry: McpAppDiagnostic) {
        var clean = entry
        clean.kind = VisibleText.capped(entry.kind, scalars: 20)
        clean.message = VisibleText.capped(entry.message, scalars: Self.maxDiagnosticText)
        clean.source = VisibleText.capped(entry.source, scalars: Self.maxDiagnosticText)
        // What browsers say about a healthy page's layout is not a problem.
        let lower = clean.message.lowercased()
        if lower.contains("resizeobserver loop completed with undelivered notifications")
            || lower.contains("resizeobserver loop limit exceeded") { return }
        guard phase != .closed, diagnostics.count < Self.maxDiagnostics, !diagnostics.contains(clean) else { return }
        diagnostics.append(clean)
        if Self.reportable.contains(clean.kind) { report() }
    }

    private static let reportable = ["error", "resource", "rejection", "csp", "closed"]

    /// The first few go to the server once: kinds and addresses only.
    private func report() {
        guard !reported, !reportDue else { return }
        reportDue = true
        Task { @MainActor [weak self, pacing] in
            try? await pacing.sleep(1.5)
            guard let self, self.reportDue else { return }
            self.reportDue = false
            self.reported = true
            let errors = self.diagnostics.filter { Self.reportable.contains($0.kind) }.prefix(5)
                .map { (kind: $0.kind, source: $0.source.isEmpty ? nil : $0.source) }
            guard !errors.isEmpty else { return }
            try? await self.client.reportMcpAppErrors(conversation: self.app.conversationID, connector: self.app.app.connector,
                                                      uri: self.app.app.uri, errors: errors)
        }
    }

    // MARK: The end

    private func kill(_ why: ClosedBy) {
        guard phase == .ready else { return }
        let message = switch why {
        case .leaving: "The page left its document, so the view was closed."
        case .flooding: "The page sent too much, so the view was closed."
        case .stopping: "The page stopped, so the view was closed."
        }
        add(McpAppDiagnostic(kind: "closed", message: message))
        end()
        closedBy = why
        phase = .closed
        ended?()
    }

    /// The web view did not load the page, or what drew it ended.
    public func stopped() { kill(.stopping) }

    private func end() {
        round += 1
        setFullScreen(false, byUser: false)
        post = nil
        ready = false
        linkRequest = nil
        link = nil
        denyAll()
    }

    /// The view is taken away: a question still open is answered "deny".
    public func close() {
        guard phase != .closed else { return }
        if phase == .ready, ready { post?(MCPAppBridge.request(0, "ui/resource-teardown", [:])) }
        end()
        phase = .closed
        reportDue = false
    }

    /// Mounts the page again: what it was doing is lost, as with any reload.
    public func reload() {
        guard document != nil else { return }
        end()
        closedBy = nil
        phase = .ready
        bucket = McpAppBucket(capacity: McpAppBucket.burst * 2, perSecond: McpAppBucket.perSecond)
        initializations = 0
        told = [:]
        height = Self.initialHeight
        measured = false
        suggested = false
        diagnostics = []
        reported = false
        reportDue = false
        callTimes = []
        lastInput = .distantPast
        linkInput = .distantPast
        generation += 1
    }
}

#if os(macOS) || os(Linux)
extension ChatEngine {
    /// A session for a tool's page; nil where the server shows none.
    public func appSession(_ app: LiveApp) -> McpAppSession? {
        guard let account, account.pages.features["mcpApps"] == true else { return nil }
        return McpAppSession(app: app, client: account.client)
    }
}
#endif
