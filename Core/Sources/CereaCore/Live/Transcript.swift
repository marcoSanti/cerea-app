import Foundation

/// Messages that will not change, as built before. A reply that is written redraws the chat many
/// times a second, and building every message of a long chat each time takes tens of milliseconds.
final class TranscriptCache {
    struct Entry {
        var message: Message
        /// What the chat held before this message and after it.
        var before: ChatItems, after: ChatItems
        var live: LiveMessage
        /// The thumbnails asked for while it was built, with what there was then.
        var thumbnails: [(id: String, data: Data?)] = []
    }
    fileprivate var entries: [String: Entry] = [:]
    fileprivate var names: [String: String] = [:]
    fileprivate var answers: [String] = []
    /// What a settled message records of agent sessions: decoding it costs, and is asked as often.
    private var sessions: [String: (message: Message, updates: [AgentSessionUpdate])] = [:]

    func sessionUpdates(of message: Message) -> [AgentSessionUpdate] {
        if let held = sessions[message.id], held.message == message {
            // The same message as this one: comparing them next time is cheap.
            sessions[message.id]?.message = message
            return held.updates
        }
        let found = message.updates.compactMap(\.agentSession)
        #if DEBUG
        decoded.append(message.id)
        #endif
        sessions[message.id] = message.isUnfinished ? nil : (message, found)
        return found
    }

    #if DEBUG
    /// The messages whose session updates were decoded, not taken from here, for the tests.
    private(set) var decoded: [String] = []
    /// The messages built, not taken from here, for the tests.
    private(set) var built: [String] = []
    fileprivate func note(_ id: String) { built.append(id) }
    #endif
}

/// Turns a branch of a chat into what is shown. Pure: everything it needs comes in.
struct TranscriptBuilder {
    var modelNames: [String: String] = [:]
    /// Open asks of this chat, newest first.
    var approvals: [Approval] = []
    /// Asks whose answer is on its way.
    var answering: Set<String> = []
    /// Asks answered here, with what became of them.
    var answered: [(Approval, LiveAnswer)] = []
    /// Messages not sent, with why.
    var unsent: [String: LiveProblem] = [:]
    /// What a reply is writing now, by message.
    var drafts: [String: [ReplyDraft]] = [:]
    /// Thumbnails by the id of the file shown.
    var thumbnail: (String) -> Data? = { _ in nil }
    /// Set while a message is built for the cache: what it asked `thumbnail` for.
    fileprivate var asked: Asked?
    fileprivate final class Asked { var thumbnails: [(id: String, data: Data?)] = [] }
    var conversationID = ""
    /// Tools' pages are shown.
    var apps = false
    /// A reply of the chat is being written: nothing can be tried again meanwhile.
    var replying = false
    var cache: TranscriptCache?
    /// Whole texts read for versions that build on a deleted one.
    var wholes: [ArtifactWholeKey: String] = [:]
    /// False while earlier messages of the branch are not loaded.
    var whole = true

    func messages(tree: MessageTree, path: [Message]) -> [LiveMessage] { build(tree: tree, path: path).messages }

    func build(tree: MessageTree, path: [Message]) -> (messages: [LiveMessage], items: ChatItems) {
        var items = ChatItems()
        items.artifacts.wholes = wholes
        items.whole = whole
        var out: [LiveMessage] = []
        let shown = path.filter { $0.role.known != .system }
        // Only those that an edit names: the whole path would change with every message.
        let named = Set(shown.flatMap { $0.artifactEdits.compactMap(\.branchId) })
        if !named.isEmpty { items.artifacts.branchPoints = named.intersection(path.map(\.id)) }
        let placed = placeAsks(shown)
        if let cache {
            let answers = answered.map { "\($0.0.id) \($0.1)" }
            if cache.names != modelNames || cache.answers != answers {
                cache.entries = [:]
                cache.names = modelNames
                cache.answers = answers
            }
        }
        for message in shown {
            // Only what nothing outside the message can still change.
            let settled = !message.isUnfinished && placed[message.id] == nil && unsent[message.id] == nil
            var live: LiveMessage
            // A picture's thumbnail comes later, and can be let go again: it is as built only while
            // the thumbnails are what they were.
            if settled, let held = cache?.entries[message.id], held.message == message, held.before == items,
               held.thumbnails.allSatisfy({ thumbnail($0.id) == $0.data }) {
                live = held.live
                // The same values as these: comparing them next time is cheap.
                cache?.entries[message.id]?.before = items
                items = held.after
                // The same message as this one: comparing them next time is cheap.
                cache?.entries[message.id]?.message = message
            } else {
                let before = items
                var builder = self
                builder.asked = Asked()
                live = builder.build(message, asks: placed[message.id] ?? [], items: &items)
                #if DEBUG
                cache?.note(message.id)
                #endif
                cache?.entries[message.id] = settled
                    ? .init(message: message, before: before, after: items, live: live,
                            thumbnails: builder.asked?.thumbnails ?? []) : nil
            }
            if let position = tree.position(of: message.id), position.count > 1 {
                (live.branchIndex, live.branchCount) = (position.index, position.count)
            }
            if replying, live.blocks.contains(where: \.offersRetry) { live.retryBlocked = true }
            out.append(live)
        }
        addHandEdits(&out, shown, items)
        return (out, items)
    }

    /// "You edited …" where the user was when saving. Added afterwards: a later message moves it.
    private func addHandEdits(_ out: inout [LiveMessage], _ shown: [Message], _ items: ChatItems) {
        let placed = handEditPlacements(shown)
        guard !placed.isEmpty else { return }
        for i in out.indices {
            for card in placed[out[i].id] ?? [] {
                let key = card.messageID + ":edit:" + card.edit.id
                guard let artifact = items.artifact(card.edit.identifier),
                      let version = artifact.versions.first(where: { $0.editID == key }) else { continue }
                out[i].blocks.append(.edited(LiveArtifact(id: key, identifier: artifact.identifier, version: version.number,
                                                          title: version.title, kind: version.type.rawValue,
                                                          content: version.content)))
            }
        }
    }

    private func build(_ message: Message, asks: [Approval], items: inout ChatItems) -> LiveMessage {
        let user = message.role.known == .user
        var blocks: [LiveBlock] = []
        if user {
            attachments(message.files, into: &blocks)
            let text = message.parts.filter { $0.type.known == .text }.map(\.text).joined(separator: "\n\n")
            if !text.isEmpty { blocks.append(.markdown(text)) }
        } else {
            let refs = items.apply(message)
            reply(message, asks: asks, items: &items, refs: refs, into: &blocks)
        }
        if let problem = unsent[message.id] { blocks.append(.notSent(problem)) }
        var live = LiveMessage(id: message.id, role: user ? .user : .assistant, blocks: blocks)
        live.time = parseDate(message.createdAt)
        if user {
            live.dictated = message.dictated == true
            live.origin = message.origin.flatMap { $0 == "typed" ? nil : $0 }
        }
        if !user {
            live.stats = message.stats ?? message.updates.last { $0.turnStats != nil }?.turnStats?.stats
            live.route = message.route
            let model = live.stats?.model ?? message.route?.model
            live.model = model.map { modelNames[$0] ?? $0 }
            live.streaming = message.isUnfinished
        }
        return live
    }

    /// Each open ask goes to the message it names, or to the last reply when it names none here.
    private func placeAsks(_ path: [Message]) -> [String: [Approval]] {
        var out: [String: [Approval]] = [:]
        let ids = Set(path.map(\.id))
        let last = path.last { $0.role.known == .assistant }?.id
        for ask in approvals.reversed() {
            guard let target = ask.messageId.flatMap({ ids.contains($0) ? $0 : nil }) ?? (ask.messageId == nil ? last : nil) else { continue }
            out[target, default: []].append(ask)
        }
        return out
    }

    private func attachments(_ files: [MessageFile], into blocks: inout [LiveBlock]) {
        var images: [LiveFile] = [], others: [LiveFile] = []
        for (index, file) in files.enumerated() {
            var live = self.file(id: file.versionId ?? file.fileId ?? "\(index):\(file.name)", name: file.name, mime: file.mime,
                                 size: file.size, fileID: file.fileId, versionID: file.versionId,
                                 gone: file.available == false, withheld: file.withheld != nil)
            live.pages = file.pages
            live.reader = file.readerModel
            live.readerFallback = file.readerFallback == true
            live.unread = file.extractionError.map { _ in file.extractionReason ?? "" }
            if file.mime.hasPrefix("image/") && file.withheld == nil { images.append(live) } else { others.append(live) }
        }
        if !images.isEmpty { blocks.append(.images(images)) }
        if !others.isEmpty { blocks.append(.files(others)) }
    }

    /// Files a run or a tool made: a card where each was last made in this reply. Made again, a file
    /// keeps its version's id with other content, so `turn` is part of what is shown.
    private func made(_ files: [(file: ProducedFile, turn: Int)], into blocks: inout [LiveBlock]) {
        var images: [LiveFile] = [], others: [LiveFile] = []
        for (file, turn) in files {
            let mime = FileKind.mime(of: file.name)
            let id = (file.versionId ?? "made/" + file.name) + (turn > 1 ? "/\(turn)" : "")
            var live = self.file(id: id, name: file.name, mime: mime, size: file.size, fileID: file.fileId,
                                 versionID: file.versionId, gone: file.uploaded == false, withheld: false)
            (live.prompt, live.revisedPrompt) = (file.prompt, file.revisedPrompt)
            if FileKind.isPicture(mime), live.ref != nil { images.append(live) } else { others.append(live) }
        }
        if !images.isEmpty { blocks.append(.images(images)) }
        if !others.isEmpty { blocks.append(.files(others)) }
    }

    private func file(id: String, name: String, mime: String, size: Int?, fileID: String?, versionID: String?,
                      gone: Bool, withheld: Bool) -> LiveFile {
        var live = LiveFile(id: id, name: name, mime: mime, size: size)
        live.withheld = withheld
        if let fileID, let versionID, !gone, !withheld {
            live.ref = FileVersionRef(conversationID: conversationID, fileID: fileID, versionID: versionID)
            if mime.hasPrefix("image/") {
                live.thumbnail = thumbnail(id)
                asked?.thumbnails.append((id, live.thumbnail))
            }
        }
        return live
    }

    // MARK: A reply

    private func reply(_ message: Message, asks: [Approval], items: inout ChatItems, refs: [String: ArtifactRef],
                       into blocks: inout [LiveBlock]) {
        let streaming = message.isUnfinished
        let updates = message.updates
        var tools: [String: LiveTool] = [:]
        var made: [MessageFile] = message.files
        var placed: Set<String> = []
        var failure: String?
        // The run's row stands for the call that started it.
        var runCalls: Set<String> = []
        // How often each file was made; its card is where it was made last.
        var madeCount: [String: Int] = [:]

        // Calls a code run made: they sit under the run, not among the reply's own.
        var parents: [String: String] = [:]
        var children: [String: [String]] = [:]
        for update in updates {
            if let tool = update.tool, let parent = tool.parentUuid, parents[tool.uuid] == nil {
                parents[tool.uuid] = parent
                children[parent, default: []].append(tool.uuid)
            }
        }
        var called: [String: String] = [:]
        // A helper's card stands for the call that asked for it.
        let helpers = Set(updates.compactMap { $0.subAgent?.uuid ?? $0.browse?.uuid })

        // Gathered first: a tool's call, progress and result are separate updates.
        for update in updates {
            if let tool = update.tool { merge(tool, subtype: update.subtype, message: message.id, into: &tools, called: &called) }
            if let run = update.codeExecution {
                merge(run, into: &tools)
                if let call = run.toolUuid { runCalls.insert(call) }
                for file in run.files where !file.name.isEmpty { madeCount[file.name, default: 0] += 1 }
            }
            if let file = update.file, !made.contains(where: { $0.fileId == file.fileId && $0.name == file.name }) {
                made.append(MessageFile(file))
            }
            if let turn = update.turnState, turn.state == "failed" { failure = turn.error ?? turn.reason ?? failure }
            if let status = update.statusUpdate, status.status == "error" { failure = status.message ?? failure }
        }

        var madeSoFar: [String: Int] = [:]

        func finished(_ uuid: String) -> LiveTool? {
            guard var tool = tools[uuid] else { return nil }
            if tool.state == .running, !streaming { tool.state = .failed }
            if tool.state != .running { tool.progress = nil }
            tool.nested = (children[uuid] ?? []).compactMap { finished($0) }
            return tool
        }

        func place(_ update: ReplyUpdate) {
            switch update.type.known {
            case .tool:
                guard let uuid = update.tool?.uuid, parents[uuid] == nil, !helpers.contains(uuid),
                      !runCalls.contains(uuid) || update.subtype == "error",
                      placed.insert(uuid).inserted, let tool = finished(uuid) else { return }
                blocks.append(.tool(tool))
                pages(of: tool, into: &blocks)
                // One the reply also lists as made by it has its own card.
                let own = tool.pictures.filter { picture in !made.contains { $0.versionId == picture.ref?.versionID } }
                if !own.isEmpty { blocks.append(.images(own)) }
            case .codeExecution:
                guard let run = update.codeExecution else { return }
                if let id = run.executionId, placed.insert(id).inserted, var tool = finished(id) {
                    // The calls name the call that started the run.
                    let call = run.toolUuid ?? updates.first { $0.codeExecution?.executionId == id && $0.codeExecution?.toolUuid != nil }?.codeExecution?.toolUuid
                    if let call { tool.nested += (children[call] ?? []).compactMap { finished($0) } }
                    tool.step = ToolStep(words: .runCode)
                    blocks.append(.tool(tool))
                    pages(of: tool, into: &blocks)
                }
                var last: [(file: ProducedFile, turn: Int)] = []
                for file in run.files where !file.name.isEmpty {
                    let turn = madeSoFar[file.name, default: 0] + 1
                    madeSoFar[file.name] = turn
                    if turn == madeCount[file.name] { last.append((file, turn)) }
                }
                self.made(last, into: &blocks)
            case .subAgent:
                guard let agent = update.subAgent else { return }
                let call = tools[agent.uuid]
                var live = LiveSubAgent(id: agent.uuid, title: agent.title, state: .done)
                live.kind = agent.preset == "research" ? .research : .delegate
                live.model = agent.model.map { modelNames[$0] ?? $0 }
                live.steps = agent.steps.enumerated().map { i, step in
                    var row = LiveTool(id: "\(agent.uuid)/\(i)", name: step.tool,
                                       state: step.outcome == "ok" ? .done : step.outcome == "running" && streaming ? .running : .failed,
                                       summary: step.label)
                    row.refused = step.outcome == "refused"
                    return row
                }
                // A call moved to the background answers with a note for the assistant.
                if agent.status != "background", call?.state == .done { live.answer = call?.result }
                if call?.state == .failed { live.failure = call?.result }
                live.phase = Self.phase(agent.status, answered: live.answer != nil, failed: live.failure != nil,
                                        streaming: streaming)
                live.state = Self.run(live.phase)
                if live.phase == .working || live.phase == .waiting { live.activity = agent.activity }
                replace(.subAgent(live), in: &blocks) { if case .subAgent(let a) = $0 { return a.id == agent.uuid }; return false }
            case .browse:
                guard let browse = update.browse else { return }
                var live = LiveSubAgent(id: browse.uuid, title: browse.goal, state: .done)
                live.kind = .browse
                live.model = browse.model.map { modelNames[$0] ?? $0 }
                live.steps = browse.steps.map {
                    LiveTool(id: "\(browse.uuid)/\($0.id)", name: $0.action, state: run($0.state, false), summary: $0.page ?? $0.note)
                }
                live.phase = Self.phase(browse.status, answered: false, failed: false, streaming: streaming)
                live.state = Self.run(live.phase)
                if live.phase == .working || live.phase == .waiting { live.activity = browse.waitingOn ?? browse.activity }
                live.report = browse.stopNote ?? browse.stopDetail
                live.place = browse.where?.name ?? browse.where?.kind
                live.lastAddress = browse.finalUrl
                live.leftOpen = browse.leftOpen
                if let call = tools[browse.uuid], call.state == .done { live.answer = call.result }
                replace(.subAgent(live), in: &blocks) { if case .subAgent(let a) = $0 { return a.id == browse.uuid }; return false }
            case .plan:
                guard let plan = update.plan else { return }
                let steps = plan.steps.map { step in
                    let state: LiveStep.State = switch step.status {
                    case "completed", "done": .done
                    case "in_progress", "running": streaming ? .running : .pending
                    case "skipped", "cancelled": .skipped
                    default: .pending
                    }
                    return LiveStep(label: step.label ?? step.step, state: state)
                }
                let done = steps.allSatisfy { $0.state == .done || $0.state == .skipped }
                var card = LiveTask(id: plan.uuid, title: plan.goal, state: done ? .done : streaming ? .running : .waiting,
                                    detail: plan.explanation)
                card.kind = .plan
                card.steps = steps
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == plan.uuid }; return false }
            case .memory:
                guard let memory = update.memory, placed.insert("memory/" + memory.uuid).inserted else { return }
                blocks.append(.memory(memory))
            case .backgroundTask:
                guard let task = update.backgroundTask else { return }
                var card = LiveTask(id: task.taskId, title: task.summary ?? task.text ?? task.taskId,
                                    state: run(task.state, task.state == "running"))
                card.result = task.text
                card.followUp = task.followUp == true
                card.automatic = task.automatic == true
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == task.taskId }; return false }
            case .agentSession:
                guard let session = update.agentSession else { return }
                var card = LiveTask(id: session.sessionId, title: session.title,
                                    state: session.action == "finished" || session.action == "ended" ? .done : .running,
                                    detail: session.labels.map { "\($0.device) · \($0.workspace)" })
                card.kind = .session
                card.session = LiveTaskSession(computer: session.deviceId, workspace: session.workspaceId,
                                               agent: session.sessionId, action: session.action, wake: session.wake)
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == session.sessionId }; return false }
            case .elicitation:
                guard let ask = update.elicitation, let id = ask.request?.elicitationId ?? ask.elicitationId,
                      !asks.contains(where: { $0.id == id }), placed.insert("ask/" + id).inserted else { return }
                // Answered before: what was asked and what became of it. An open one is the card.
                if let card = done(id) { blocks.append(.ask(card)); return }
                let all = updates.compactMap(\.elicitation).filter { ($0.request?.elicitationId ?? $0.elicitationId) == id }
                let action = all.compactMap(\.action).last
                if action == nil {
                    if all.compactMap(\.request).last?.reviewing == true {
                        if streaming { blocks.append(.note(.reviewing)) }
                        return
                    }
                    // Nobody answered in time, or the reply ended first. One that can still be answered
                    // comes with the list of approvals.
                    guard !streaming || all.contains(where: { $0.hasExpired() }) else { return }
                }
                let request = all.compactMap(\.request).first
                var card = LiveAsk(id: id, title: request?.message ?? request?.toolApproval?.tool ?? "")
                card.tool = request?.toolApproval?.tool
                card.server = request?.server
                card.arguments = request?.toolApproval?.args.map { Self.pretty(.object($0)) }
                card.url = request?.url
                card.status = switch action {
                case nil: .expired
                case "accept": .answered(request?.toolApproval == nil ? .answered : .allowed)
                case "decline": .answered(.denied)
                default: .answered(.cancelled)
                }
                blocks.append(.ask(card))
            default:
                break
            }
        }

        // Only the latest: it says how it stands now. A run that ended half way shows nothing.
        if let summary = updates.last(where: { $0.compaction != nil })?.compaction {
            if summary.status == "running", streaming { blocks.append(.compaction(running: true)) }
            else if summary.status == "done" {
                blocks.append(.compaction(running: false, summary: summary.summary.flatMap { $0.isEmpty ? nil : $0 }))
            }
        }

        let sorted = updates.enumerated().sorted { ($0.element.afterPart, $0.offset) < ($1.element.afterPart, $1.offset) }.map(\.element)
        var next = 0
        for (index, part) in message.parts.enumerated() {
            while next < sorted.count, sorted[next].afterPart <= index { place(sorted[next]); next += 1 }
            switch part.type.known {
            case .reasoning:
                if !part.text.isEmpty { blocks.append(.reasoning(text: part.text, running: streaming && !part.complete)) }
            case .artifact:
                if let ref = refs[part.id] { blocks.append(.artifact(artifact(part, message: message.id, ref: ref, items: items))) }
            default:
                let text = Citations.replaced(in: part.text, growing: streaming && !part.complete)
                if !text.isEmpty { blocks.append(.markdown(text)) }
            }
        }
        while next < sorted.count { place(sorted[next]); next += 1 }

        // An artifact a tool is still writing has its card at once.
        for draft in streaming ? drafts[message.id] ?? [] : [] {
            guard let made = draft.artifactDraft else { continue }
            let ref = items.apply(draft: made, of: message)
            // The finished part is here: its card stands for it.
            if ref == nil, made.identifier != nil, made.command != "update", message.parts.contains(where: { $0.identifier == made.identifier && $0.complete }) {
                continue
            }
            blocks.append(.artifact(LiveArtifact(id: "\(message.id)/draft-\(draft.id)",
                                                 identifier: ref?.identifier ?? made.identifier ?? "",
                                                 version: ref?.version ?? items.artifact(made.identifier ?? "")?.versions.count ?? -1,
                                                 title: made.title ?? items.artifact(made.identifier ?? "")?.latest.title ?? made.identifier ?? "",
                                                 kind: ArtifactKind.normalize(made.artifactType ?? items.artifact(made.identifier ?? "")?.latest.type.rawValue).rawValue,
                                                 content: made.content, complete: false)))
        }

        // A call too long to be there yet says that it is being written.
        for draft in streaming ? drafts[message.id] ?? [] : [] {
            guard let writing = draft.toolDraft, draft.artifactDraft == nil, tools[writing.toolCallId] == nil else { continue }
            var tool = LiveTool(id: "draft/" + draft.id, name: writing.name, state: .running)
            tool.writingBytes = writing.bytes ?? 0
            blocks.append(.tool(tool))
        }

        let produced = made.filter { file in !file.name.isEmpty && madeCount[file.name] == nil }
        attachments(produced, into: &blocks)
        // Answered, and the reply does not record it yet.
        for (ask, _) in answered where ask.messageId == message.id && !placed.contains("ask/" + ask.id) {
            if let card = done(ask.id) { blocks.append(.ask(card)) }
        }
        for ask in asks { blocks.append(.ask(live(ask))) }
        for i in blocks.indices {
            guard case .ask(var card) = blocks[i], case .answered = card.status else { continue }
            card.replies = Self.replies(to: card.id, in: updates.compactMap(\.elicitation))
            blocks[i] = .ask(card)
        }
        hideAsking(&blocks)
        if streaming, let turn = updates.last(where: { $0.turnState != nil })?.turnState, turn.state == "running",
           let retry = turn.retry {
            blocks.append(.note(.retrying(attempt: Int(retry.attempt), reason: ToolSteps.line(retry.message, max: 200),
                                          next: retry.next.map { Date(timeIntervalSince1970: $0 / 1000) })))
        }
        // Only the newest state says whether it still waits.
        if streaming, let turn = updates.last(where: { $0.turnState != nil })?.turnState, turn.state == "waiting",
           let until = turn.until {
            blocks.append(.waiting(until: Date(timeIntervalSince1970: until / 1000),
                                   reason: turn.reason.map { ToolSteps.line($0, max: 120) }.flatMap { $0.isEmpty ? nil : $0 }))
        }
        if message.status?.known == .failed { blocks.append(.failure(reason: failure ?? "", canRetry: true)) }
        if message.status?.known == .stopped { blocks.append(.stopped) }
    }

    private func done(_ id: String) -> LiveAsk? {
        guard let (ask, answer) = answered.first(where: { $0.0.id == id }) else { return nil }
        var card = live(ask)
        card.status = .answered(answer)
        return card
    }

    /// A question's card stands for the call that asked it: the call's row is its raw JSON.
    private func hideAsking(_ blocks: inout [LiveBlock]) {
        var cards = blocks.filter { if case .ask = $0 { return true }; return false }.count
        for i in blocks.indices.reversed() where cards > 0 {
            guard case .tool(let tool) = blocks[i], tool.name == "ask_user_question", tool.state != .failed else { continue }
            blocks.remove(at: i)
            cards -= 1
        }
    }

    /// The same card as it now is, where it first appeared.
    private func replace(_ block: LiveBlock, in blocks: inout [LiveBlock], same: (LiveBlock) -> Bool) {
        if let i = blocks.firstIndex(where: same) { blocks[i] = block } else { blocks.append(block) }
    }

    static func phase(_ status: String, answered: Bool, failed: Bool, streaming: Bool) -> LiveWorkPhase {
        if status == "background" { return .background }
        if answered || status == "done" { return .done }
        if failed && status != "stopped" || status == "failed" { return .failed }
        if status == "stopped" { return .stopped }
        // Parked on an approval: nothing streams, and it is not cut off.
        if status == "waiting" { return .waiting }
        return streaming ? .working : .stopped
    }

    static func run(_ phase: LiveWorkPhase) -> LiveRun {
        switch phase {
        case .working: .running
        case .waiting: .waiting
        case .done, .background: .done
        case .failed, .stopped: .failed
        }
    }

    private func run(_ status: String, _ streaming: Bool) -> LiveRun {
        switch status {
        case "done", "completed", "success", "ok", "finished": .done
        case "failed", "error", "cancelled", "interrupted", "denied", "stopped": .failed
        case "waiting", "needs_user", "awaiting_input", "blocked": .waiting
        default: streaming ? .running : .done
        }
    }

    /// `called`: by call, the name of one of Cerea's own tools; its words come from its input.
    /// The pages of a call and of the calls made inside it, shown whether or not the rows are open.
    private func pages(of tool: LiveTool, into blocks: inout [LiveBlock]) {
        if let app = tool.app { blocks.append(.app(app)) }
        for nested in tool.nested { pages(of: nested, into: &blocks) }
    }

    private func merge(_ update: ToolUpdate, subtype: String?, message: String, into tools: inout [String: LiveTool],
                       called: inout [String: String]) {
        var tool = tools[update.uuid] ?? LiveTool(id: update.uuid, name: "", state: .running)
        if update.truncated == true { tool.truncated = true }
        if let call = update.call ?? update.result?.call {
            if tool.name.isEmpty { tool.name = call.name }
            if update.builtin == true { called[update.uuid] = call.name }
            if let parameters = call.parameters, !parameters.isEmpty, tool.arguments == nil {
                tool.arguments = Self.pretty(.object(parameters))
                tool.summary = Self.summary(parameters)
                if let name = called[update.uuid] { tool.step = ToolSteps.step(name: name, parameters: parameters) }
            }
            if tool.step == nil, let name = called[update.uuid] { tool.step = ToolSteps.step(name: name, parameters: [:]) }
        }
        if subtype == "progress", let done = update.progress {
            let lines = (update.message ?? "").split(separator: "\n").map { ToolSteps.line(String($0), max: 200) }
            tool.progress = LiveProgress(done: done, total: update.total, lines: lines.filter { !$0.isEmpty })
        }
        if let result = update.result {
            tool.state = result.status == "success" ? .done : .failed
            tool.result = result.message ?? result.outputs.flatMap(Self.text)
            // In a chat of the user's only: a session's calls have no stored page.
            if apps, !conversationID.isEmpty {
                tool.app = LiveApp(conversationID: conversationID, messageID: message, update: update,
                                   parameters: update.call?.parameters)
            }
            tool.pictures = Self.pictures(result.outputs ?? []).map { found in
                file(id: found.version, name: found.name, mime: found.mime, size: found.size, fileID: found.file,
                     versionID: found.version, gone: false, withheld: false)
            }
            if tool.state == .done, let text = tool.result {
                switch tool.step?.words {
                case .webSearch: tool.hits = ToolResults.webHits(text)
                case .searchKnowledge: tool.passages = ToolResults.passages(text)
                default: break
                }
            }
        } else if subtype == "error" {
            tool.state = .failed
            tool.result = update.message
        }
        tools[update.uuid] = tool
    }

    private func merge(_ update: CodeExecutionUpdate, into tools: inout [String: LiveTool]) {
        guard let id = update.executionId else { return }
        var tool = tools[id] ?? LiveTool(id: id, name: "python", state: .running)
        if let code = update.code { tool.arguments = code }
        if let outcome = update.outcome {
            tool.state = outcome.ok ? .done : .failed
            tool.result = [outcome.stdout, outcome.stderr, outcome.result, outcome.error].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        tools[id] = tool
    }

    static func summary(_ parameters: [String: JSONValue]) -> String? {
        for key in ["query", "q", "url", "path", "prompt", "title", "command"] {
            if let value = parameters[key]?.string, !value.isEmpty { return String(value.prefix(80)) }
        }
        return parameters.sorted { $0.key < $1.key }.compactMap { $0.value.string }.first.map { String($0.prefix(80)) }
    }

    static func pretty(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? ""
    }

    /// The pictures among a tool's output that the chat keeps as files.
    static func pictures(_ outputs: [JSONValue]) -> [(file: String, version: String, name: String, mime: String, size: Int?)] {
        var found: [(file: String, version: String, name: String, mime: String, size: Int?)] = []
        func walk(_ value: JSONValue) {
            if let list = value.array { return list.forEach(walk) }
            if let content = value["content"] { walk(content) }
            guard let file = value["fileId"]?.string, let version = value["versionId"]?.string,
                  let mime = value["mimeType"]?.string ?? value["mime"]?.string, FileKind.isPicture(mime),
                  !found.contains(where: { $0.version == version }) else { return }
            var size: Int?
            if case .int(let bytes)? = value["size"] { size = bytes }
            found.append((file, version, value["name"]?.string ?? "picture." + (mime.split(separator: "/").last.map(String.init) ?? "png"),
                          mime, size))
        }
        outputs.forEach(walk)
        return found
    }

    /// The texts of a tool's output, or the output as JSON.
    static func text(_ outputs: [JSONValue]) -> String? {
        var texts: [String] = []
        func walk(_ value: JSONValue) {
            if let text = value["text"]?.string { texts.append(text); return }
            if let list = value.array { list.forEach(walk) }
            else if let content = value["content"] { walk(content) }
        }
        outputs.forEach(walk)
        if !texts.isEmpty { return texts.joined(separator: "\n") }
        return outputs.isEmpty ? nil : pretty(.array(outputs))
    }

    /// A card shows the version as the whole reply left it.
    private func artifact(_ part: MessagePart, message: String, ref: ArtifactRef, items: ChatItems) -> LiveArtifact {
        let version = items.artifact(ref.identifier)?.version(ref.version)
        // A change that fits nothing: what it would have written is all there is.
        let content = version?.content ?? (part.edits ?? []).map(\.new).joined(separator: "\n")
        return LiveArtifact(id: "\(message)/\(part.id)", identifier: ref.identifier, version: ref.version,
                            title: version?.title ?? part.title ?? ref.identifier,
                            kind: (version?.type ?? ArtifactKind.normalize(part.artifactType)).rawValue,
                            language: version?.language ?? part.language, content: content, complete: version?.complete ?? true)
    }

    // MARK: Asks

    func live(_ ask: Approval) -> LiveAsk {
        var card = LiveAsk(id: ask.id, title: ask.title)
        card.askedBy = ask.askedBy
        card.server = ask.server
        card.tool = ask.tool
        card.message = ask.message
        card.notes = ask.notes
        card.facts = ask.facts.map { [$0.label, $0.value] }
        // The connector is where it comes from, not a danger.
        card.risks = ask.risks.map { LiveRisk($0.label, warns: !["connector", "readonly"].contains($0.id)) }
        card.arguments = ask.argumentsText
        card.url = ask.url
        card.picture = ask.picture.flatMap { Data(base64Encoded: $0.base64) }
        card.expires = parseDate(ask.expiresAt)
        card.fields = ask.fields.map { Self.field($0) }
        let accepts = ask.actions.indices.filter { ask.actions[$0].action.known == .accept }
        // The narrowest yes stands out.
        let primary = accepts.first { ask.actions[$0].content?["scope"]?.string == "once" } ?? accepts.last
        card.actions = ask.actions.enumerated().map { i, a in
            LiveAction(id: String(i), label: a.label, help: a.help,
                       role: a.action.known == .accept ? (i == primary ? .primary : .allow) : .deny)
        }
        card.status = answering.contains(ask.id) ? .sending : .open
        card.stepped = ask.kind.known == .question
        return card
    }

    static func field(_ f: ApprovalField, locale: Locale = .current) -> LiveField {
        let kind: LiveField.Kind
        switch f.kind.known {
        case .boolean: kind = .toggle
        case .number: kind = .number(integer: f.integer == true)
        case .select:
            kind = .choice(options: (f.options ?? []).map { LiveOption(value: $0.value, label: $0.label, description: $0.description) },
                           multiple: f.multiple == true, other: f.otherLabel)
        default: kind = .text
        }
        var field = LiveField(id: f.name, label: f.title ?? f.name, kind: kind)
        field.limits = AnswerLimits(format: f.format, number: f.kind.known == .number, integer: f.integer == true,
                                    minimum: f.minimum, maximum: f.maximum, minLength: f.minLength,
                                    maxLength: f.maxLength, minItems: f.minItems, maxItems: f.maxItems)
        field.description = f.description
        field.required = f.required
        switch f.default {
        case .string(let v)?: field.initial = [v]
        case .bool(let v)?: field.initial = [v ? "true" : "false"]
        case .int(let v)?: field.initial = [String(v)]
        // As the user writes a number, so that it reads back as the same one.
        case .number(let v)?: field.initial = [String(v).replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")]
        case .array(let v)?: field.initial = v.compactMap(\.string)
        default: break
        }
        if f.format == "date" { field.initial = field.initial.map { String($0.prefix(10)) } }
        return field
    }

    /// The values a form was answered with, in the order its fields were asked, under their titles
    /// and with a choice's words in place of its value.
    static func replies(to id: String, in updates: [ElicitationUpdate]) -> [LiveReply] {
        let own = updates.filter { ($0.request?.elicitationId ?? $0.elicitationId) == id }
        guard let content = own.compactMap(\.content).last else { return [] }
        return (own.compactMap(\.request).first?.fields ?? []).compactMap { field in
            guard let name = field["name"]?.string, let value = content[name] else { return nil }
            var reply = LiveReply(label: field["title"]?.string ?? name)
            let options = field["options"]?.array ?? []
            func words(_ value: JSONValue) -> String {
                switch value {
                case .string(let text): options.first { $0["value"]?.string == text }?["label"]?.string ?? text
                case .int(let number): String(number)
                case .number(let number): String(number)
                case .bool(let flag): String(flag)
                default: pretty(value)
                }
            }
            if case .bool(let flag) = value { reply.flag = flag }
            else { reply.text = value.array.map { $0.map(words).joined(separator: ", ") } ?? words(value) }
            return reply
        }
    }

    /// What an answer sends: the action's own values and what was filled in, typed by field.
    static func answer(_ ask: Approval, action index: Int, values: [String: [String]],
                       locale: Locale = .current) -> (action: String, content: [String: JSONValue]?)? {
        guard ask.actions.indices.contains(index) else { return nil }
        let action = ask.actions[index]
        var content = action.content ?? [:]
        if action.action.known == .accept {
            for f in ask.fields {
                let list = (values[f.name] ?? []).filter { !$0.allSatisfy(\.isWhitespace) }
                guard let first = list.first else { continue }
                switch f.kind.known {
                case .boolean: content[f.name] = .bool(first == "true")
                case .number:
                    let trimmed = first.trimmingCharacters(in: .whitespaces)
                    if let n = Int(trimmed) { content[f.name] = .int(n) }
                    else if let d = AnswerRules.number(trimmed, locale: locale) { content[f.name] = .number(d) }
                    else { content[f.name] = .string(first) }
                case .select where f.multiple == true: content[f.name] = .array(list.map(JSONValue.string))
                default: content[f.name] = .string(first)
                }
            }
        }
        return (action.action.raw, content.isEmpty ? nil : content)
    }
}

extension MessageFile {
    init(_ produced: FileUpdate) {
        self.init(fileId: produced.fileId, versionId: produced.versionId, name: produced.name,
                  mime: produced.mime ?? "application/octet-stream", size: nil, available: nil,
                  withheld: produced.withheld, pages: nil, durationSeconds: nil, extractionError: nil)
    }
}
