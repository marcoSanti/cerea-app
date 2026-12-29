#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What a session cost and the user's quotas, for the popover of the context meter.
@MainActor
@Observable
public final class SessionUsageModel {
    public private(set) var usage: CodeUsage?
    public private(set) var quotas: [UsageReport.Section] = []
    public private(set) var phase = CodePhase.loading
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef

    public init(_ context: PageContext, ref: AgentRef) { self.context = context; self.ref = ref }

    public func load() async {
        let client = context.client, ref = ref
        switch await context.code({ try await client.agentUsage(ref) }) {
        case .success(let found): usage = found; phase = .ready
        case .failure(let problem): phase = .failed(problem)
        case nil: return
        }
        // Without them the popover still says what the session cost.
        if context.has("usage"), case .success(let report)? = await context.code({ try await client.usage() }) {
            // Figures without a limit are no quota; one whose figures are not told is.
            quotas = report.sections.compactMap { section in
                var out = section
                out.entries = section.entries.filter { $0.limit != nil || $0.noFigures == true || $0.unknown == true }
                return out.error == nil && out.entries.isEmpty ? nil : out
            }
        }
    }
}

/// The permission rules of a session and the exceptions "Always" added.
@MainActor
@Observable
public final class SessionRulesModel {
    public private(set) var rules: CodeRules?
    public private(set) var reviewer: CodeReviewerStatus?
    public private(set) var phase = CodePhase.loading
    public private(set) var removing: Set<String> = []
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef

    public init(_ context: PageContext, ref: AgentRef) { self.context = context; self.ref = ref }

    public func load() async {
        let client = context.client, ref = ref
        switch await context.code({ try await client.agentRules(ref) }) {
        case .success(let found): rules = found; phase = .ready
        case .failure(let problem): if rules == nil { phase = .failed(problem) } else { self.problem = problem }
        case nil: return
        }
        if case .success(let found)? = await context.code({ try await client.reviewerStatus() }) { reviewer = found }
    }

    public func remove(_ id: String) async {
        guard !removing.contains(id) else { return }
        removing.insert(id)
        problem = nil
        defer { removing.remove(id) }
        let client = context.client, ref = ref
        if case .failure(let found)? = await context.code({ try await client.removeAgentRule(ref, rule: id) }) {
            problem = found
        }
        // After no answer it may be gone all the same.
        await load()
    }
}

/// Which connectors one session has, of those the user lets sessions there have.
@MainActor
@Observable
public final class SessionConnectorsModel {
    public private(set) var options: [CodeSessionConnectors.Option] = []
    public private(set) var selected: Set<String> = []
    public private(set) var phase = CodePhase.loading
    public private(set) var saving = false
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef

    public init(_ context: PageContext, ref: AgentRef) { self.context = context; self.ref = ref }

    public func load() async {
        let client = context.client, ref = ref
        switch await context.code({ try await client.sessionConnectors(ref) }) {
        case .success(let found):
            options = found.options
            selected = Set(found.selected)
            phase = .ready
        case .failure(let problem): phase = .failed(problem)
        case nil: break
        }
    }

    public func set(_ key: String, on: Bool) async {
        guard !saving, options.first(where: { $0.key == key })?.locked != true else { return }
        let before = selected
        if on { selected.insert(key) } else { selected.remove(key) }
        saving = true
        problem = nil
        defer { saving = false }
        let client = context.client, ref = ref, keys = options.map(\.key).filter(selected.contains)
        switch await context.code({ try await client.setSessionConnectors(ref, keys: keys) }) {
        case .success(let now): selected = Set(now)
        case .failure(let found):
            problem = found
            selected = before
            // It may have been taken.
            if found == .unsure { await load() }
        case nil: break
        }
    }
}

/// "Fork from here": where the new session goes and what it is told first.
@MainActor
@Observable
public final class ForkModel {
    public struct Target: Equatable, Sendable {
        public var computer: String
        public var folder: String?
        public var mode: String?
        public var model: String?
    }
    public private(set) var target: Target
    public var prompt = ""
    public private(set) var folders: [CodeWorkspace] = []
    public private(set) var modes: [AgentEngineMode] = []
    public private(set) var models: [AgentEngineModel] = []
    public private(set) var loading = true
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef
    @ObservationIgnored private let engine: String
    @ObservationIgnored private let sourceFolder: String
    /// The message the copy stops at; nil: the whole conversation.
    @ObservationIgnored public let upto: String?
    @ObservationIgnored private let canCopy: Bool
    @ObservationIgnored private var reads = 0

    public init(_ context: PageContext, ref: AgentRef, engine: String, folder: String, mode: String?, model: String?,
                upto: String?, canCopy: Bool) {
        self.context = context; self.ref = ref; self.engine = engine; sourceFolder = folder
        self.upto = upto; self.canCopy = canCopy
        target = Target(computer: ref.computer, folder: folder, mode: mode, model: model)
    }

    /// The engine can copy the session itself: same computer and folder, and a turn to stop at.
    public var copies: Bool {
        canCopy && upto != nil && target.computer == ref.computer && target.folder == sourceFolder
    }

    public func choose(computer: String) async {
        guard computer != target.computer else { return }
        target.computer = computer
        target.folder = nil
        folders = []; modes = []; models = []
        await load()
    }

    public func choose(folder: String) { target.folder = folder }
    public func choose(mode: String?) { target.mode = mode }
    public func choose(model: String?) { target.model = model }

    public func load() async {
        reads += 1
        let read = reads
        loading = true
        problem = nil
        let client = context.client, computer = target.computer, engine = engine
        let found = await context.code {
            async let folders = client.codeWorkspaces(computer: computer)
            async let modes = client.agentModes(computer: computer, engine: engine, workspace: nil)
            async let models = client.agentModels(computer: computer, engine: engine, workspace: nil)
            return (try await folders, try await modes, try await models)
        }
        guard read == reads else { return }
        loading = false
        switch found {
        case .success(let (folders, modes, models)):
            self.folders = folders; self.modes = modes; self.models = models
            if !folders.contains(where: { $0.id == target.folder }) { target.folder = folders.first?.id }
            if !modes.contains(where: { $0.id == target.mode }) { target.mode = modes.first?.id }
            if !models.contains(where: { $0.id == target.model }) { target.model = nil }
        case .failure(let found): problem = found
        case nil: break
        }
    }

    public var ready: Bool { !busy && !loading && target.folder != nil && !prompt.allSatisfy(\.isWhitespace) }

    /// The new session; nil when it was not made or not known to be.
    public func submit() async -> AgentRef? {
        guard ready else { return nil }
        busy = true
        problem = nil
        defer { busy = false }
        let client = context.client, ref = ref, to = target, copies = copies, upto = upto
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await context.code({
            try await client.handoffAgent(ref, prompt: text, target: to.computer, workspace: to.folder, mode: to.mode,
                                          model: to.model, upto: upto, native: copies)
        }) {
        case .success(let made): return AgentRef(computer: made.computerId, agent: made.agent.id)
        case .failure(let found): problem = found
        case nil: break
        }
        return nil
    }
}
#endif
