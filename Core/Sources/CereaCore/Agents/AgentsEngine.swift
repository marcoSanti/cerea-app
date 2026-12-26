#if os(macOS) || os(Linux)
import Foundation

/// The sign-in the agent screens work with: the chats' own client.
public struct AgentsAccount: Sendable {
    public var client: CereaClient
    /// Whose it is; empty while not known.
    public var key: String
    public init(client: CereaClient, key: String) { self.client = client; self.key = key }
}

/// The system, as far as the agent screens need it.
public struct AgentsEnvironment {
    public var pacing: Pacing = .real
    /// Where the commands the user has allowed are remembered, by computer.
    public var preferences: any LivePreferences = HeldPreferences()
    public var notify: @MainActor (LiveNotification) -> Void
    /// Words that were to be sent and were not, for the message box they were typed in.
    public var returnUnsent: @MainActor ([UnsentText]) -> Void = { _ in }
    /// The type of a file the user adds.
    public var mimeType: @MainActor (URL) -> String = AgentsEnvironment.type(of:)

    public init(notify: @escaping @MainActor (LiveNotification) -> Void = { _ in }) {
        self.notify = notify
    }

    public static func type(of file: URL) -> String {
        let known = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                     "webp": "image/webp", "heic": "image/heic", "pdf": "application/pdf", "txt": "text/plain",
                     "md": "text/markdown", "csv": "text/csv", "json": "application/json", "html": "text/html",
                     "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                     "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                     "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                     "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "mp4": "video/mp4",
                     "zip": "application/zip"]
        return known[file.pathExtension.lowercased()] ?? "application/octet-stream"
    }
}

/// Kept only while the app runs.
final class HeldPreferences: LivePreferences {
    private var values: [String: String] = [:]
    func string(_ key: String) -> String? { values[key] }
    func set(_ value: String?, forKey key: String) { values[key] = value }
}

/// The agent screens: computers, their sessions, the session on screen and what is done there. It
/// turns them into an `AgentsState`, told through `onChange`. `ChatEngine` tells it who is signed
/// in and of the feed's news. See docs/agents.md.
///
/// Everything of one sign-in is in an `AgentsSpace`, thrown away whole with it, so that a late
/// answer never writes to another account.
@MainActor
public final class AgentsEngine: AgentsActions {
    let env: AgentsEnvironment
    /// Called after one or more changes.
    public var onChange: (() -> Void)?
    /// Set in the phase `.signInAgain`: what the recent sign-in is asked for with.
    public var reauthentication: Reauthentication? { space?.reauthentication }
    /// The server says the sign-in is over.
    var signInEnded: (@MainActor () -> Void)?

    private(set) var space: AgentsSpace?
    private(set) var appActive = true
    private(set) var suspended = false
    private var changeScheduled = false

    public init(environment: AgentsEnvironment) { env = environment }

    public var state: AgentsState { space?.state ?? AgentsState() }

    func changed() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            changeScheduled = false
            onChange?()
        }
    }

    /// What agent sessions were sent and do not have yet, for their drafts.
    func unsentTexts() -> [UnsentText] { space?.unsentTexts() ?? [] }

    // MARK: The account and the system

    /// Who is signed in; nil after sign-out.
    public func setAccount(_ new: AgentsAccount?) {
        if let new, let space, space.client.session.server == new.client.session.server,
           space.key == new.key || space.key.isEmpty || new.key.isEmpty {
            space.client = new.client
            if !new.key.isEmpty { space.key = new.key }
            // A new sign-in while one was asked for: see whether it will do. Refusals still to
            // come of what was asked before it say nothing about it.
            if space.lapsed {
                space.signIns += 1
                space.refreshMachines()
            }
            return
        }
        if new == nil, space == nil { return }
        space?.close()
        space = new.map { AgentsSpace(account: $0, engine: self) }
        space?.start()
        changed()
    }

    /// After a recent sign-in: everything goes on.
    public func signedInAgain() { space?.signedInAgain() }

    public func setActive(_ active: Bool) { appActive = active }

    /// Another network: the streams of the old one are dead.
    public func networkChanged() {
        guard !suspended else { return }
        space?.cancelReads()
        space?.stopStreams()
        space?.reload()
    }

    public func suspend() {
        suspended = true
        space?.cancelReads()
        space?.stopStreams()
    }

    public func resume() {
        guard suspended else { return }
        suspended = false
        space?.reload()
    }

    // MARK: Chats

    /// Sessions of a chat being deleted: out of the lists until `settle`.
    func hide(_ refs: [AgentRef]) { space?.hide(refs) }
    /// `deleted`: they are gone; else they come back. `unlisted`: others may be gone too.
    func settle(_ refs: [AgentRef], deleted: Bool, unlisted: Bool = false) {
        space?.settle(refs, deleted: deleted, unlisted: unlisted)
    }
    /// Chats were archived, unarchived or deleted: their sessions' entries go with them.
    func chatsChanged() { space?.chatsChanged() }

    // MARK: The feed

    func take(_ event: FeedEvent) { space?.take(event) }
    /// What a `snapshot` of the feed says of agents.
    func take(_ agents: FeedAgents) { space?.take(agents) }

    // MARK: What the user does

    public func reload() { space?.reload() }
    public func readComputers() { space?.refreshMachines(sessions: false) }
    /// Held here too: a chat can be on screen before the account is known.
    var watched: Set<AgentRef> = []
    public func watch(_ refs: Set<AgentRef>) {
        watched = refs
        space?.watch(refs)
    }
    public func open(_ ref: AgentRef?, in place: AgentPlace) { space?.open(ref, in: place) }
    public func send(_ text: String, to ref: AgentRef) -> Bool { space?.send(text, to: ref) ?? false }
    /// Sends again a message that was not sent (its block is `.notSent`). Only on the user's word.
    public func retry(_ message: String, of ref: AgentRef) { space?.retry(message, of: ref) }
    public func withdraw(_ queued: String, of ref: AgentRef) { space?.withdraw(queued, of: ref) }
    public func confirmCommand(_ message: String, of ref: AgentRef) { space?.confirmCommand(message, of: ref) }
    public func cancelCommand(_ message: String, of ref: AgentRef) -> String? { space?.cancelCommand(message, of: ref) }
    public func stop(_ ref: AgentRef) { space?.stop(ref) }
    public func loadEarlier(_ ref: AgentRef) { space?.loadEarlier(ref) }
    public func answer(_ ask: String, action: String, values: [String: [String]], of ref: AgentRef) {
        space?.answer(ask, action: action, values: values, of: ref)
    }
    public func setPermissions(_ permissions: AgentPermissions, of ref: AgentRef) { space?.setPermissions(permissions, of: ref) }
    public func setModel(_ id: String, of ref: AgentRef) { space?.setModel(id, of: ref) }
    public func setMode(_ id: String, of ref: AgentRef) { space?.setMode(id, of: ref) }
    public func stopAndSend(_ text: String, to ref: AgentRef) -> Bool { space?.stopAndSend(text, to: ref) ?? false }
    public func compact(_ ref: AgentRef) { space?.compact(ref) }
    public func undo(_ message: String?, of ref: AgentRef) { space?.undo(message, of: ref) }
    public func tryAgain(_ message: String, text: String, of ref: AgentRef) { space?.tryAgain(message, text: text, of: ref) }
    public func loadCommands(_ ref: AgentRef) { space?.loadCommands(ref) }
    public func setEffort(_ effort: String?, of ref: AgentRef) { space?.setEffort(effort, of: ref) }
    public func attach(_ files: [URL], temporary: Bool, to ref: AgentRef) { space?.attach(files, temporary: temporary, to: ref) }
    public func removeAttachment(_ id: String, of ref: AgentRef) { space?.removeAttachment(id, of: ref) }
    public func rename(_ ref: AgentRef, to title: String) { space?.rename(ref, to: title) }
    public func delete(_ ref: AgentRef) { space?.delete(ref) }
    public func keepAsOwn(_ ref: AgentRef) { space?.keepAsOwn(ref) }
    public func showChanges(_ scope: AgentChanges.Scope?) { space?.showChanges(scope) }
    public func beginStart(computer: String?, folder: String?) { space?.beginStart(computer: computer, folder: folder) }
    public func updateStart(_ change: (inout AgentStart) -> Void) { space?.updateStart(change) }
    public func cancelStart() { space?.cancelStart() }
    public func start(_ text: String) { space?.startSession(text) }
    public func dismissNotice() { space?.dismissNotice() }
}
#endif
