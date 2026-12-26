#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The user's settings on the server, for every page that shows or changes one.
///
/// A choice is shown at once and taken back if the server refuses it. Each field has one request at a
/// time: a choice made while one is on its way is sent after it, and only the newest one.
@MainActor
@Observable
public final class SettingsStore {
    public struct Change {
        /// What has one request at a time, such as "webSearch" or "toolOverrides/model".
        let field: String
        let patch: SettingsPatch
        let apply: (inout Settings) -> Void
    }

    public private(set) var phase = ListPhase.loading
    /// What the last refused change said, by field, until that field is changed again.
    public private(set) var failures: [String: LiveProblem] = [:]
    /// The server's settings, with the choices still on their way.
    public private(set) var settings: Settings?

    /// The document readers the user can choose from. Empty when the server offers none.
    public private(set) var documentReaders: [DocumentReader] = []
    public private(set) var deletingChats = false

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private var confirmed: Settings?
    @ObservationIgnored private var sending: [String: Change] = [:]
    @ObservationIgnored private var waiting: [String: Change] = [:]
    @ObservationIgnored private var reads = 0
    /// What the server took, by field, each with its place in that order: a read that was on its way
    /// then may not have it yet.
    @ObservationIgnored private var taken: [String: (at: Int, apply: (inout Settings) -> Void)] = [:]
    @ObservationIgnored private var takes = 0

    public init(_ context: PageContext) { self.context = context }

    public func load() async {
        reads += 1
        let read = reads
        if case .failed = phase { phase = .loading }
        let before = takes
        let answer = await context.attempt { try await context.client.settings() }
        guard read == reads, let answer else { return }
        switch answer {
        case .success(var found):
            for change in taken.values where change.at > before { change.apply(&found) }
            confirmed = found
            phase = .loaded
            publish()
            context.settingsChanged(settings)
        case .failure(let problem):
            if settings == nil { phase = .failed(problem) }
        }
        // The row is left out where the list can't be had.
        if case .success(let page)? = await context.attempt({ try await context.client.documentReaders() }) {
            documentReaders = page.items
        }
    }

    /// For a form with Save: the server's answer is waited for, and its refusal thrown.
    public func saveInstructions(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var patch = SettingsPatch()
        patch.setInstructions(trimmed.isEmpty ? nil : trimmed)
        try await context.client.setSettings(patch)
        take("instructions") { $0.instructions = trimmed.isEmpty ? nil : trimmed }
        publish()
        context.settingsChanged(confirmed)
        return trimmed
    }

    /// Every chat, those in projects too.
    public func deleteAllChats(sessions: SessionsDecision = .nothing) async -> PageContext.Outcome {
        guard !deletingChats else { return .cancelled }
        deletingChats = true
        defer { deletingChats = false }
        let client = context.client
        let outcome = await context.deleting(sessions, going: sessions.going()) {
            try await client.deleteAllConversations(agents: sessions.agents)
        }
        if outcome == .done { context.chatsDeleted() }
        return outcome
    }

    public var saving: Bool { !sending.isEmpty }
    public func saving(_ field: String) -> Bool { sending[field] != nil || waiting[field] != nil }

    public func change(_ change: Change) {
        guard confirmed != nil else { return }
        failures[change.field] = nil
        if sending[change.field] != nil {
            waiting[change.field] = change
            publish()
            return
        }
        sending[change.field] = change
        publish()
        Task { await send(change) }
    }

    private func send(_ first: Change) async {
        var change = first
        while true {
            let patch = change.patch
            guard let answer = await context.attempt({ try await context.client.setSettings(patch) }) else { return }
            switch answer {
            case .success:
                take(change.field, change.apply)
            case .failure(let problem):
                // A newer choice is still to be tried: its answer counts.
                if waiting[change.field] == nil { failures[change.field] = problem }
            }
            guard let next = waiting.removeValue(forKey: change.field) else { break }
            sending[change.field] = next
            change = next
            publish()
        }
        sending[change.field] = nil
        publish()
        context.settingsChanged(confirmed)
    }

    private func take(_ field: String, _ apply: @escaping (inout Settings) -> Void) {
        takes += 1
        taken[field] = (takes, apply)
        if confirmed != nil { apply(&confirmed!) }
    }

    private func publish() {
        guard var shown = confirmed else { return }
        // Fields are independent, so the order does not matter; a newer choice goes over an older one.
        for change in sending.values { change.apply(&shown) }
        for change in waiting.values { change.apply(&shown) }
        if settings != shown { settings = shown }
    }
}

// MARK: The changes

extension SettingsStore.Change {
    private static func one(_ field: String, _ patch: (inout SettingsPatch) -> Void,
                            _ apply: @escaping (inout Settings) -> Void) -> Self {
        var out = SettingsPatch()
        patch(&out)
        return Self(field: field, patch: out, apply: apply)
    }

    public static func defaultModel(_ id: String) -> Self {
        one("defaultModel", { $0.setDefaultModel(id) }, { $0.defaultModelId = id })
    }
    public static func instructions(_ text: String?) -> Self {
        one("instructions", { $0.setInstructions(text) }, { $0.instructions = text?.isEmpty == false ? text : nil })
    }
    public static func language(_ code: String?) -> Self {
        one("language", { $0.setLanguage(code) }, { $0.language = code })
    }
    public static func webSearch(_ on: Bool) -> Self {
        one("webSearch", { $0.setWebSearch(on) }, { $0.webSearchEnabled = on })
    }
    public static func toolApproval(_ policy: ToolApproval) -> Self {
        one("toolApproval", { $0.setToolApproval(policy) }, { $0.toolApprovalPolicy = Open(policy) })
    }
    public static func memory(_ on: Bool) -> Self {
        one("memory", { $0.setMemory(on) }, { $0.memoryEnabled = on })
    }
    public static func relayedCoordination(_ on: Bool) -> Self {
        one("relayedCoordination", { $0.setRelayedCoordination(on) }, { $0.relayedCoordinationEnabled = on })
    }
    public static func showRedactionValues(_ on: Bool) -> Self {
        one("showRedactionValues", { $0.setShowRedactionValues(on) }, { $0.showRedactionValues = on })
    }
    /// The place is kept when the mode is not "place", so it is there when the user comes back to it.
    public static func location(mode: String, place: String?) -> Self {
        one("location", { $0.setLocation(mode: mode, place: place) },
            { $0.locationMode = mode; $0.locationPlace = place?.isEmpty == false ? place : nil })
    }
    public static func billingAccount(_ id: String?) -> Self {
        one("billingAccount", { $0.setBillingAccount(id) }, { $0.billingAccountId = id })
    }
    public static func documentReader(_ id: String?) -> Self {
        one("documentReader", { $0.setDocumentReader(id) }, { $0.documentReaderId = id })
    }
    public static func notification(_ event: NotificationEvent, _ on: Bool) -> Self {
        one("notifications/" + event.rawValue, { $0.setNotification(event.rawValue, on) }, {
            var all = $0.notifications ?? .init()
            all[event] = on
            $0.notifications = all
        })
    }
    public static func override(_ kind: SettingsPatch.ModelOverride, model: String, _ on: Bool?) -> Self {
        one(kind.rawValue + "/" + model, { $0.setOverride(kind, model: model, on) }, {
            switch kind {
            case .images: Self.put(&$0.imageOverrides, model, on)
            case .tools: Self.put(&$0.toolOverrides, model, on)
            case .reasoning: Self.put(&$0.reasoningOverrides, model, on)
            case .artifacts: Self.put(&$0.artifactOverrides, model, on)
            }
        })
    }

    private static func put(_ record: inout [String: Bool]?, _ key: String, _ value: Bool?) {
        var all = record ?? [:]
        all[key] = value
        record = all
    }
}

/// What the account can be told about, on the devices where notifications are on.
public enum NotificationEvent: String, CaseIterable, Sendable {
    case permission, agentTurn, scheduleRun, backgroundTask, chatTurn
}

extension Settings.Notifications {
    public subscript(_ event: NotificationEvent) -> Bool? {
        get {
            switch event {
            case .permission: permission
            case .agentTurn: agentTurn
            case .scheduleRun: scheduleRun
            case .backgroundTask: backgroundTask
            case .chatTurn: chatTurn
            }
        }
        set {
            switch event {
            case .permission: permission = newValue
            case .agentTurn: agentTurn = newValue
            case .scheduleRun: scheduleRun = newValue
            case .backgroundTask: backgroundTask = newValue
            case .chatTurn: chatTurn = newValue
            }
        }
    }
}
#endif
