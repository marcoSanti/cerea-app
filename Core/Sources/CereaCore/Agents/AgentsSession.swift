#if os(macOS) || os(Linux)
import Foundation

/// A message the user sent that the session does not have yet.
struct AgentPendingSend {
    let id: String
    let text: String
    let files: [LiveFile]
    let uploads: [String]
    let date = Date()
    /// Why it was not sent; nil while it is on its way, or has arrived.
    var problem: LiveProblem?
    /// It may have arrived: looked for before it is sent again.
    var unsure = false
    /// What the session's permissions must be set to before it is sent.
    var needs: AgentPermissions?
    /// `needs` is only because it is not known what the computer has.
    var doubtful = false
    /// Handed to the server, which has not refused it.
    var posted = false
    /// The command it runs, while it waits for the user's word.
    var confirm: AgentCommandRecord?
    /// What was attached, to give back when the command is not run.
    var attached: [PendingFile] = []
}

/// One session that is, or was lately, on screen.
@MainActor
final class SessionView {
    let ref: AgentRef
    var fold = TimelineFold()
    var follower: AgentFollower?
    var task: Task<Void, Never>?
    var link = AgentFollowSnapshot.Phase.connecting
    /// The stream gave up, or there is no such session.
    var dead = false
    var gone = false
    var used = 0

    var record: AgentRecord?
    var cwd: String?
    var parent: AgentRef?
    let details = Coalesced()

    var subagents: [AgentSubagentRecord] = []
    let subagentReads = Coalesced()

    var models: [AgentEngineModel] = []
    /// What `models` are of.
    var modelsOf: String?
    var commands: [AgentCommandRecord]?
    /// Held while the list is read for the message box.
    var readingCommands = false
    var modes: [AgentEngineMode] = []
    var undone = false
    var startedByTitle: String?

    var attachments: [PendingFile] = []
    var pending: [AgentPendingSend] = []
    /// The send before the next one.
    var sending: Task<Void, Never>?
    var permissions = PermissionRequests()
    var loadingEarlier = false
    var earlierFailed = false

    var answering: Set<String> = []
    var answered: [(Approval, LiveAnswer)] = []
    var withdrawn: Set<String> = []
    let cache = TranscriptCache()

    init(ref: AgentRef) { self.ref = ref }

    func stopFollowing() {
        task?.cancel()
        task = nil
        follower = nil
        if !dead { link = .connecting }
    }

    func close() {
        stopFollowing()
        for attachment in attachments { drop(attachment) }
        attachments = []
    }

    func drop(_ attachment: PendingFile) {
        attachment.cancelled = true
        attachment.task?.cancel()
        if attachment.temporary { try? FileManager.default.removeItem(at: attachment.file) }
    }

    /// Whether the session has the message.
    func has(_ messageID: String) -> Bool {
        fold.messages.contains { $0.messageId == messageID } || fold.queued.contains { $0.messageId == messageID }
    }
}

extension AgentsSpace {
    /// Sessions whose transcript is kept after they were left.
    private static let kept = 8

    // MARK: On screen

    func open(_ ref: AgentRef?, in place: AgentPlace) {
        let previous = place == .window ? openRef : besideRef
        var other = place == .window ? besideRef : openRef
        // A session is followed in one place at a time.
        if ref != nil, other == ref { other = nil }
        if place == .window { (openRef, besideRef) = (ref, other) } else { (besideRef, openRef) = (ref, other) }
        if openRef != changesRef { closeChanges() }
        if let previous, previous != openRef, previous != besideRef { views[previous]?.stopFollowing() }
        if let ref {
            let view = views[ref] ?? SessionView(ref: ref)
            views[ref] = view
            viewUses += 1
            view.used = viewUses
            prune()
            load(view)
            refreshAsks(ref.computer)
            if !linksAsked.contains(ref) { refreshLinks() }
        }
        changed()
    }

    private func prune() {
        let idle = views.values.filter { view in
            view.ref != openRef && view.ref != besideRef && view.attachments.isEmpty && view.pending.isEmpty
                && !view.permissions.open
        }.sorted { $0.used < $1.used }
        for view in idle.prefix(max(0, views.count - Self.kept)) {
            view.close()
            views[view.ref] = nil
        }
    }

    private func shown(_ view: SessionView) -> Bool {
        views[view.ref] === view && (view.ref == openRef || view.ref == besideRef)
    }

    /// What is read for a session on screen, and its stream.
    func load(_ view: SessionView) {
        if view.dead { view.stopFollowing(); view.dead = false; view.gone = false }
        follow(view)
        readDetail(view)
        readSubagents(view)
    }

    func follow(_ view: SessionView) {
        guard !closed, !lapsed, !engine.suspended, shown(view), view.follower == nil, !view.dead else { return }
        let follower = AgentFollower(client: client, ref: view.ref, fold: view.fold, pacing: pacing)
        view.follower = follower
        let states = follower.states()
        view.task = Task { [weak self, weak view] in
            for await snapshot in states {
                guard let self, let view, !closed, view.follower === follower else { break }
                took(snapshot, view)
            }
        }
    }

    private func took(_ snapshot: AgentFollowSnapshot, _ view: SessionView) {
        let before = view.fold
        view.fold = snapshot.fold
        view.link = snapshot.phase
        let fold = view.fold
        if fold.askRevision != before.askRevision { refreshAsks(view.ref.computer) }
        if fold.subagentRevision != before.subagentRevision { readSubagents(view) }
        if before.loaded, turn(view, before) != turn(view, fold), turn(view, fold) != .running {
            readDetail(view)
            if view.ref == changesRef { readChanges() }
        }
        settle(view)
        switch snapshot.phase {
        case .gone:
            view.dead = true
            view.gone = true
            refreshTree(view.ref.computer)
        case .failed: view.dead = true
        case .lapsed(let renewal):
            view.stopFollowing()
            lapse(renewal)
        default: break
        }
        changed()
    }

    /// Messages that have arrived are no longer pending.
    private func settle(_ view: SessionView) {
        view.pending.removeAll { view.has($0.id) }
        view.withdrawn.formIntersection(view.fold.queued.map(\.messageId))
    }

    func readDetail(_ view: SessionView) {
        view.details.run(pacing, every: 2) { [weak self, weak view] in
            guard let self, let view, !closed, !lapsed, !engine.suspended, shown(view) else { return false }
            let client = client, ref = view.ref, mark = view.permissions.mark
            guard case .success(let detail)? = await attempt({ try await client.agentDetail(ref) }) else { return !closed }
            view.record = detail.agent
            permissionsSeen(view, detail.agent, since: mark)
            view.cwd = detail.cwd
            view.parent = detail.agent.parentId.map { AgentRef(computer: ref.computer, agent: $0) }
            if trees[ref.computer]?.agents[ref.agent] != nil {
                // The list's `treeState` is not in the detail.
                var agent = detail.agent
                agent.treeState = agent.treeState ?? trees[ref.computer]?.agents[ref.agent]?.treeState
                trees[ref.computer]?.agents[ref.agent] = agent
            }
            readModels(view)
            changed()
            return true
        }
    }

    private func readModels(_ view: SessionView) {
        guard let record = view.record, view.parent == nil else { return }
        let of = record.engineId + "\n" + record.workspaceId
        guard view.modelsOf != of else { return }
        view.modelsOf = of
        readModes(view, record)
        let client = client, computer = view.ref.computer
        Task { [weak self, weak view] in
            let found = await self?.attempt {
                try await client.agentModels(computer: computer, engine: record.engineId, workspace: record.workspaceId)
            }
            guard let self, let view else { return }
            if case .success(let models)? = found { view.models = models } else { view.modelsOf = nil }
            changed()
        }
    }

    private func readSubagents(_ view: SessionView) {
        view.subagentReads.run(pacing, every: 3) { [weak self, weak view] in
            guard let self, let view, !closed, !lapsed, !engine.suspended, shown(view) else { return false }
            let client = client, ref = view.ref
            guard case .success(let found)? = await attempt({ try await client.agentSubagents(ref) }) else { return !closed }
            view.subagents = found
            changed()
            return true
        }
    }

    func loadEarlier(_ ref: AgentRef) {
        guard let view = views[ref], !view.loadingEarlier, view.fold.hasMore, let asked = view.fold.before else { return }
        view.loadingEarlier = true
        view.earlierFailed = false
        changed()
        let client = client, follower = view.follower
        Task { [weak self, weak view] in
            let found = await self?.attempt { () -> AgentMessagePage? in
                // The follower holds what the stream goes on writing to.
                if let follower { try await follower.loadEarlier(); return nil }
                return try await client.agentMessages(ref, before: asked)
            }
            guard let self, let view, let found else { return }
            view.loadingEarlier = false
            switch found {
            case .success(let page): if let page { view.fold.prepend(page, asked: asked) }
            case .failure: view.earlierFailed = true
            }
            changed()
        }
    }

    // MARK: What is shown of it

    func turn(_ view: SessionView, _ fold: TimelineFold) -> AgentSession.Turn {
        if let state = fold.state {
            let retrying = state.retry.map { AgentSession.Turn.retrying(attempt: Int($0.attempt), message: $0.message) }
            switch state.state {
            case "running": return retrying ?? .running
            case "waiting", "awaiting_input": return .waiting
            case "done": return .idle
            case "failed": return .failed(state.error ?? state.reason ?? "")
            default: return retrying ?? .idle
            }
        }
        switch (record(view.ref) ?? view.record)?.state.known {
        case .running: return .running
        case .waiting_approval: return .waiting
        case .error: return .failed("")
        default: return .idle
        }
    }

    private static func plan(_ fold: TimelineFold) -> [AgentPlanItem] {
        for wire in fold.messages.reversed() {
            guard let plan = wire.message.updates.last(where: { $0.plan != nil })?.plan else { continue }
            return plan.steps.map { step in
                let state: AgentPlanItem.State = switch step.status {
                case "completed", "done": .done
                case "in_progress", "running": .running
                case "skipped", "cancelled", "canceled": .cancelled
                default: .pending
                }
                return AgentPlanItem(text: step.label ?? step.step, state: state)
            }
        }
        return []
    }

    static func permissions(_ wire: AgentPermissionWire?) -> AgentPermissions? {
        switch wire {
        case .deny: .plan
        case .ask: .ask
        case .auto: .auto
        case .allow: .allow
        case nil: nil
        }
    }

    func session(_ view: SessionView) -> AgentSession {
        let ref = view.ref
        var out = AgentSession(ref: ref)
        let record = record(ref) ?? view.record
        let tree = trees[ref.computer]
        out.title = record?.title ?? ""
        out.computer = machines.first { $0.id == ref.computer }?.name ?? ""
        out.folder = record.flatMap { tree?.folder($0.workspaceId)?.name }
            ?? view.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        // One deleted elsewhere is not there to show.
        out.phase = view.gone ? .failed : view.fold.loaded ? .ready : view.dead ? .failed : .loading
        out.link = switch view.link {
        case .live: isOnline(ref.computer) || machines.isEmpty ? .live : .offline
        case .connecting: isOnline(ref.computer) || machines.isEmpty ? .connecting : .offline
        default: .offline
        }
        out.messages = transcript(view)
        out.hasEarlier = view.fold.hasMore
        out.loadingEarlier = view.loadingEarlier
        out.earlierFailed = view.earlierFailed
        out.turn = turn(view, view.fold)
        // The stream says `running` of a turn that waits for an approval, and what is held of a
        // session just opened again may be older than the list of asks: an open ask says it.
        if out.turn == .running || out.turn == .idle, !openAsks(view).isEmpty { out.turn = .waiting }
        out.queued = view.fold.queued.filter { !view.withdrawn.contains($0.messageId) }
            .map { AgentQueued(id: $0.messageId, text: $0.text, files: $0.files ?? 0) }
        out.plan = Self.plan(view.fold)
        if let used = view.fold.usage?.used, let max = view.fold.usage?.max, max > 0 {
            out.contextUsed = min(1, Swift.max(0, used / max))
        }
        out.permissions = Self.permissions(record?.permissions?.known)
        out.models = view.models.map { AgentChoice(id: $0.id, name: $0.label, efforts: $0.efforts) }
        out.modelID = record?.modelId
        out.effort = record?.effort
        out.modes = view.modes.map { AgentChoice(id: $0.id, name: $0.label, detail: $0.description ?? "") }
        out.modeID = record?.modeId
        out.workspaceID = record?.workspaceId ?? ""
        out.engineID = record?.engineId ?? ""
        out.abilities = abilities(ref.computer, engine: record?.engineId)
        // The engine's snapshots are git's: files come back only in a repository.
        if trees[ref.computer]?.folders.first(where: { $0.id == record?.workspaceId })?.isGitRepo != true {
            out.abilities.restoresFiles = false
        }
        out.undone = view.undone
        out.staleDeny = record?.staleDeny == true
        out.stalePolicy = record?.stalePolicy == true
        if let starter = record?.startedBy {
            let at = AgentRef(computer: starter.computerId ?? ref.computer, agent: starter.agentId)
            out.startedBy = AgentStarter(ref: at, title: self.record(at)?.title ?? starter.title ?? "")
        }
        out.usedTokens = view.fold.usage?.used.flatMap { Int(exactly: $0.rounded()) }
        out.maxTokens = view.fold.usage?.max.flatMap { Int(exactly: $0.rounded()) }
        if let usage = view.fold.usage {
            func count(_ value: Double?) -> Int? { value.flatMap { Int(exactly: $0.rounded()) } }
            let tokens = AgentTokens(input: count(usage.input), output: count(usage.output),
                                     cacheRead: count(usage.cacheRead), reasoning: count(usage.reasoning))
            if tokens != AgentTokens() { out.tokens = tokens }
        }
        if out.turn == .idle {
            let listed = view.subagents.filter { $0.status == "running" }.count
            let running = max(record?.subagents?.running ?? 0, listed)
            if running > 0 { out.background = AgentBackground(running: running, waiting: record?.subagents?.waiting ?? 0) }
        }
        out.commands = view.commands.map { $0.map { AgentSlash(name: $0.name, detail: $0.description ?? "") } }
        out.attachments = view.attachments.map(\.shown)
        out.commandToConfirm = view.pending.first { $0.confirm != nil }.map { pending in
            let command = pending.confirm!
            return AgentCommandConfirm(id: pending.id, name: command.name,
                                       arguments: Self.command(pending.text)?.arguments ?? "",
                                       fromProject: command.origin == "project", runsShell: command.shell == true,
                                       shell: command.shellSnippets ?? [], files: command.fileRefs ?? [])
        }
        out.parent = view.parent ?? record?.parentId.map { AgentRef(computer: ref.computer, agent: $0) }
        out.chatID = chat(of: ref)
        out.canKeep = ownership && out.chatID != nil && out.parent == nil
        return out
    }

    // MARK: The transcript

    /// The asks of a session's screen: of a top one, those of its sub-agents too.
    private func openAsks(_ view: SessionView) -> [AgentAsk] {
        var closed: [AgentAskRef] = view.fold.looseAsks.compactMap(TimelineFold.ref)
        for wire in view.fold.messages { closed += wire.message.updates.compactMap(TimelineFold.ref) }
        closed = closed.filter { $0.state == "closed" }
        let answered = Set(view.answered.map(\.0.id))
        let sub = view.parent != nil
        return (asks[view.ref.computer] ?? []).filter { ask in
            guard sub ? ask.agentId == view.ref.agent : ask.rootAgentId == view.ref.agent else { return false }
            guard !answered.contains(Self.askID(ask)) else { return false }
            return !closed.contains { $0.id == ask.id && ($0.agentId ?? view.ref.agent) == ask.agentId }
        }
    }

    static func askID(_ ask: AgentAsk) -> String { ask.agentId + "/" + ask.id }

    /// Which action an id means, and that it still says what the card showed.
    static func actionID(_ card: Approval, _ index: Int) -> String {
        let action = card.actions[index]
        let said = TranscriptBuilder.pretty(.object([
            "label": .string(action.label), "action": .string(action.action.raw), "content": .object(action.content ?? [:]),
        ]))
        return "\(index)#\(Digest256.hex(of: Data(said.utf8)).prefix(16))"
    }

    /// What is on the card and not in the chats' own: the ids of its actions, and what "always"
    /// would let through, whole.
    static func finish(_ card: inout LiveAsk, _ ask: AgentAsk) {
        for i in card.actions.indices where ask.card.actions.indices.contains(i) {
            card.actions[i].id = actionID(ask.card, i)
        }
        cover(&card, ask)
    }

    static func cover(_ card: inout LiveAsk, _ ask: AgentAsk) {
        guard let covers = ask.alwaysCovers, !covers.isEmpty,
              let always = ask.card.actions.first(where: { $0.content?["scope"]?.string == "always" }) else { return }
        card.always = always.label
        card.covers = covers
    }

    private func transcript(_ view: SessionView) -> [LiveMessage] {
        var messages = view.fold.messages.map { wire -> Message in
            var message = wire.message
            if message.role.known == .user {
                if let command = wire.command {
                    let text = command.arguments.isEmpty ? "/\(command.name)" : "/\(command.name) \(command.arguments)"
                    message.parts = [MessagePart(id: "command", type: .text, text: text, complete: true)]
                }
            } else {
                // The plan has a place of its own, and asks are read from their list.
                message.updates.removeAll { $0.type.known == .plan || $0.type.raw == "approval" }
                if let turn = message.updates.last(where: { $0.turnState != nil })?.turnState {
                    let reason = (turn.reason ?? "").lowercased()
                    if turn.state == "failed" { message.status = Open(.failed) }
                    else if turn.state == "done", ["abort", "cancel", "stop", "interrupt"].contains(where: reason.contains) {
                        message.status = Open(.stopped)
                    }
                }
            }
            return message
        }
        let turn = turn(view, view.fold)
        var running = false
        if case .running = turn { running = true }
        if case .retrying = turn { running = true }
        if turn == .waiting { running = true }
        if running, let last = messages.indices.last, messages[last].role.known == .assistant,
           messages[last].status?.known != .failed, messages[last].status?.known != .stopped {
            messages[last].status = Open(.running)
        }

        let open = openAsks(view)
        /// The message that names an ask.
        func holder(_ ask: AgentAsk) -> String? {
            view.fold.messages.last { wire in
                wire.message.updates.contains {
                    let named = TimelineFold.ref($0)
                    return named?.id == ask.id && (named?.agentId ?? view.ref.agent) == ask.agentId
                }
            }?.id
        }
        var cards: [Approval] = []
        for ask in open {
            var card = ask.card
            card.id = Self.askID(ask)
            card.messageId = holder(ask)
            if ask.agentId != view.ref.agent { card.askedBy = ask.agentTitle ?? card.askedBy }
            cards.append(card)
        }
        // An ask needs a reply to stand in.
        if !cards.isEmpty || !view.answered.isEmpty, !messages.contains(where: { $0.role.known == .assistant }) {
            messages.append(Message(id: "asks", role: .assistant))
        }

        var builder = TranscriptBuilder()
        builder.modelNames = Dictionary(view.models.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        builder.approvals = cards.reversed()
        builder.answering = view.answering
        builder.answered = view.answered
        builder.cache = view.cache
        var out = builder.messages(tree: MessageTree(), path: messages)

        let byID = Dictionary((asks[view.ref.computer] ?? []).map { (Self.askID($0), $0) }, uniquingKeysWith: { a, _ in a })
        var placed: Set<String> = []
        var shown: [String: PresentedFile] = [:]
        for wire in view.fold.messages {
            for update in wire.message.updates {
                if let file = PresentedFile.of(update) { shown[file.callID] = file }
            }
        }
        let subagents = Dictionary(view.subagents.compactMap { s in s.toolCallId.map { ($0, s) } },
                                   uniquingKeysWith: { a, _ in a })
        for i in out.indices {
            if out[i].role != .assistant { continue }
            for j in out[i].blocks.indices {
                switch out[i].blocks[j] {
                case .ask(var card):
                    if let ask = byID[card.id] { Self.finish(&card, ask); out[i].blocks[j] = .ask(card) }
                case .tool(let tool):
                    if let file = shown[tool.id] {
                        out[i].blocks[j] = .shown(file)
                    } else if let sub = subagents[tool.id] {
                        placed.insert(sub.id)
                        out[i].blocks[j] = .subAgent(Self.block(sub, title: tool.summary))
                    }
                case .failure(let reason, _): out[i].blocks[j] = .failure(reason: reason, canRetry: false)
                default: break
                }
            }
        }
        // One whose tool call is not named, or is on an older page that is not held.
        if !view.fold.hasMore, let last = out.lastIndex(where: { $0.role == .assistant }) {
            for sub in view.subagents where !placed.contains(sub.id) {
                out[last].blocks.append(.subAgent(Self.block(sub, title: nil)))
            }
        }
        for pending in view.pending where !view.has(pending.id) {
            var blocks: [LiveBlock] = []
            if !pending.files.isEmpty { blocks.append(.files(pending.files)) }
            if !pending.text.isEmpty { blocks.append(.markdown(pending.text)) }
            if let problem = pending.problem { blocks.append(.notSent(problem)) }
            var message = LiveMessage(id: pending.id, role: .user, blocks: blocks)
            message.time = pending.date
            out.append(message)
        }
        return out
    }

    private static func block(_ sub: AgentSubagentRecord, title: String?) -> LiveSubAgent {
        let state: LiveRun = switch sub.status {
        case "running": .running
        case "failed", "canceled", "cancelled": .failed
        default: .done
        }
        return LiveSubAgent(id: sub.id, title: sub.title ?? title ?? "", state: state)
    }
}
#endif
