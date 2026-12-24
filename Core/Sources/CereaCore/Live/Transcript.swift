import Foundation

/// Messages that will not change, as built before. A reply that is written redraws the chat many
/// times a second, and building every message of a long chat each time takes tens of milliseconds.
final class TranscriptCache {
    struct Entry {
        var message: Message
        /// The artifacts as they were before this message and after it.
        var before: [String: String], after: [String: String]
        var live: LiveMessage
    }
    fileprivate var entries: [String: Entry] = [:]
    fileprivate var names: [String: String] = [:]
    fileprivate var answers: [String] = []
    #if DEBUG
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
    /// Thumbnails by version id.
    var thumbnail: (String) -> Data? = { _ in nil }
    var conversationID = ""
    /// A reply of the chat is being written: nothing can be tried again meanwhile.
    var replying = false
    var cache: TranscriptCache?

    func messages(tree: MessageTree, path: [Message]) -> [LiveMessage] {
        var artifacts: [String: String] = [:]
        var out: [LiveMessage] = []
        let shown = path.filter { $0.role.known != .system }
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
            if settled, let held = cache?.entries[message.id], held.message == message, held.before == artifacts {
                live = held.live
                artifacts = held.after
                // The same message as this one: comparing them next time is cheap.
                cache?.entries[message.id]?.message = message
            } else {
                let before = artifacts
                live = build(message, asks: placed[message.id] ?? [], artifacts: &artifacts)
                #if DEBUG
                cache?.note(message.id)
                #endif
                // A picture's thumbnail comes later, and can be let go again.
                let pictures = live.blocks.contains { if case .images = $0 { true } else { false } }
                cache?.entries[message.id] = settled && !pictures
                    ? .init(message: message, before: before, after: artifacts, live: live) : nil
            }
            if let position = tree.position(of: message.id), position.count > 1 {
                (live.branchIndex, live.branchCount) = (position.index, position.count)
            }
            if replying, live.blocks.contains(where: \.offersRetry) { live.retryBlocked = true }
            out.append(live)
        }
        return out
    }

    private func build(_ message: Message, asks: [Approval], artifacts: inout [String: String]) -> LiveMessage {
        let user = message.role.known == .user
        var blocks: [LiveBlock] = []
        if user {
            for edit in message.artifactEdits { artifacts[edit.identifier] = edit.content }
            attachments(message.files, into: &blocks)
            let text = message.parts.filter { $0.type.known == .text }.map(\.text).joined(separator: "\n\n")
            if !text.isEmpty { blocks.append(.markdown(text)) }
        } else {
            for edit in message.artifactEdits where edit.beforeAssistant == true { artifacts[edit.identifier] = edit.content }
            reply(message, asks: asks, artifacts: &artifacts, into: &blocks)
            for edit in message.artifactEdits where edit.beforeAssistant != true { artifacts[edit.identifier] = edit.content }
        }
        if let problem = unsent[message.id] { blocks.append(.notSent(problem)) }
        var live = LiveMessage(id: message.id, role: user ? .user : .assistant, blocks: blocks)
        live.time = parseDate(message.createdAt)
        if !user {
            let model = message.stats?.model ?? message.route?.model
                ?? message.updates.last { $0.turnStats != nil }?.turnStats?.stats.model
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
            let live = self.file(id: file.versionId ?? file.fileId ?? "\(index):\(file.name)", name: file.name, mime: file.mime,
                                 size: file.size, fileID: file.fileId, versionID: file.versionId,
                                 gone: file.available == false, withheld: file.withheld != nil)
            if file.mime.hasPrefix("image/") && file.withheld == nil { images.append(live) } else { others.append(live) }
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
            if mime.hasPrefix("image/") { live.thumbnail = thumbnail(versionID) }
        }
        return live
    }

    // MARK: A reply

    private func reply(_ message: Message, asks: [Approval], artifacts: inout [String: String], into blocks: inout [LiveBlock]) {
        let streaming = message.isUnfinished
        let updates = message.updates
        var tools: [String: LiveTool] = [:]
        var made: [MessageFile] = message.files
        var placed: Set<String> = []
        var failure: String?

        // Gathered first: a tool's call, progress and result are separate updates.
        for update in updates {
            if let tool = update.tool { merge(tool, subtype: update.subtype, into: &tools) }
            if let run = update.codeExecution { merge(run, into: &tools) }
            if let file = update.file, !made.contains(where: { $0.fileId == file.fileId && $0.name == file.name }) {
                made.append(MessageFile(file))
            }
            if let turn = update.turnState, turn.state == "failed" { failure = turn.error ?? turn.reason ?? failure }
            if let status = update.statusUpdate, status.status == "error" { failure = status.message ?? failure }
        }

        func place(_ update: ReplyUpdate) {
            switch update.type.known {
            case .tool:
                guard let uuid = update.tool?.uuid, update.tool?.parentUuid == nil, placed.insert(uuid).inserted,
                      var tool = tools[uuid] else { return }
                if tool.state == .running, !streaming { tool.state = .failed }
                blocks.append(.tool(tool))
            case .codeExecution:
                guard let run = update.codeExecution, run.toolUuid == nil, let id = run.executionId,
                      placed.insert(id).inserted, let tool = tools[id] else { return }
                blocks.append(.tool(tool))
            case .subAgent:
                guard let agent = update.subAgent else { return }
                let live = LiveSubAgent(id: agent.uuid, title: agent.title, state: run(agent.status, streaming),
                                        steps: agent.steps.enumerated().map { i, s in
                                            LiveTool(id: "\(agent.uuid)/\(i)", name: s.tool, state: run(s.outcome, false), summary: s.label)
                                        })
                replace(.subAgent(live), in: &blocks) { if case .subAgent(let a) = $0 { return a.id == agent.uuid }; return false }
            case .browse:
                guard let browse = update.browse else { return }
                let live = LiveSubAgent(id: browse.uuid, title: browse.goal, state: run(browse.status, streaming),
                                        steps: browse.steps.map {
                                            LiveTool(id: "\(browse.uuid)/\($0.id)", name: $0.action, state: run($0.state, false),
                                                     summary: $0.page)
                                        }, report: browse.stopNote)
                replace(.subAgent(live), in: &blocks) { if case .subAgent(let a) = $0 { return a.id == browse.uuid }; return false }
            case .plan:
                guard let plan = update.plan else { return }
                let detail = plan.steps.map { "\($0.status == "completed" || $0.status == "done" ? "☑" : "☐") \($0.label ?? $0.step)" }
                let done = plan.steps.allSatisfy { $0.status == "completed" || $0.status == "done" }
                let card = LiveTask(id: plan.uuid, title: plan.goal, state: done ? .done : streaming ? .running : .waiting,
                                    detail: detail.joined(separator: "\n"))
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == plan.uuid }; return false }
            case .backgroundTask:
                guard let task = update.backgroundTask else { return }
                let card = LiveTask(id: task.taskId, title: task.summary ?? task.text ?? task.taskId,
                                    state: run(task.state, task.state == "running"))
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == task.taskId }; return false }
            case .agentSession:
                guard let session = update.agentSession else { return }
                let card = LiveTask(id: session.sessionId, title: session.title,
                                    state: session.action == "finished" || session.action == "ended" ? .done : .running,
                                    detail: session.labels.map { "\($0.device) · \($0.workspace)" })
                replace(.task(card), in: &blocks) { if case .task(let t) = $0 { return t.id == session.sessionId }; return false }
            case .elicitation:
                guard let ask = update.elicitation, let id = ask.request?.elicitationId ?? ask.elicitationId,
                      !asks.contains(where: { $0.id == id }), placed.insert("ask/" + id).inserted else { return }
                // Answered before: what was asked and what became of it. An open one is the card.
                if let card = done(id) { blocks.append(.ask(card)); return }
                let all = updates.compactMap(\.elicitation).filter { ($0.request?.elicitationId ?? $0.elicitationId) == id }
                guard let action = all.compactMap(\.action).last else { return }
                let request = all.compactMap(\.request).first
                var card = LiveAsk(id: id, title: request?.message ?? request?.toolApproval?.tool ?? "")
                card.tool = request?.toolApproval?.tool
                card.server = request?.server
                card.arguments = request?.toolApproval?.args.map { Self.pretty(.object($0)) }
                card.url = request?.url
                card.status = .answered(action == "accept" ? (request?.toolApproval == nil ? .answered : .allowed)
                                        : action == "decline" ? .denied : .cancelled)
                blocks.append(.ask(card))
            default:
                break
            }
        }

        // Only the latest: it says how it stands now. A run that ended half way shows nothing.
        if let summary = updates.last(where: { $0.compaction != nil })?.compaction {
            if summary.status == "running", streaming { blocks.append(.compaction(running: true)) }
            else if summary.status == "done" { blocks.append(.compaction(running: false)) }
        }

        let sorted = updates.enumerated().sorted { ($0.element.afterPart, $0.offset) < ($1.element.afterPart, $1.offset) }.map(\.element)
        var next = 0
        for (index, part) in message.parts.enumerated() {
            while next < sorted.count, sorted[next].afterPart <= index { place(sorted[next]); next += 1 }
            switch part.type.known {
            case .reasoning:
                if !part.text.isEmpty { blocks.append(.reasoning(text: part.text, running: streaming && !part.complete)) }
            case .artifact:
                blocks.append(.artifact(artifact(part, message: message.id, contents: &artifacts)))
            default:
                if !part.text.isEmpty { blocks.append(.markdown(part.text)) }
            }
        }
        while next < sorted.count { place(sorted[next]); next += 1 }

        // An artifact a tool is still writing has its card at once.
        for draft in streaming ? drafts[message.id] ?? [] : [] {
            guard let made = draft.artifactDraft else { continue }
            blocks.append(.artifact(LiveArtifact(id: "\(message.id)/draft-\(draft.id)",
                                                 title: made.title ?? made.identifier ?? "",
                                                 kind: made.artifactType ?? "code", content: made.content, complete: false)))
        }

        let produced = made.filter { file in !file.name.isEmpty }
        attachments(produced, into: &blocks)
        // Answered, and the reply does not record it yet.
        for (ask, _) in answered where ask.messageId == message.id && !placed.contains("ask/" + ask.id) {
            if let card = done(ask.id) { blocks.append(.ask(card)) }
        }
        for ask in asks { blocks.append(.ask(live(ask))) }
        hideAsking(&blocks)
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

    private func run(_ status: String, _ streaming: Bool) -> LiveRun {
        switch status {
        case "done", "completed", "success", "ok", "finished": .done
        case "failed", "error", "cancelled", "interrupted", "denied", "stopped": .failed
        case "waiting", "needs_user", "awaiting_input", "blocked": .waiting
        default: streaming ? .running : .done
        }
    }

    private func merge(_ update: ToolUpdate, subtype: String?, into tools: inout [String: LiveTool]) {
        var tool = tools[update.uuid] ?? LiveTool(id: update.uuid, name: "", state: .running)
        if let call = update.call ?? update.result?.call {
            if tool.name.isEmpty { tool.name = call.name }
            if let parameters = call.parameters, !parameters.isEmpty, tool.arguments == nil {
                tool.arguments = Self.pretty(.object(parameters))
                tool.summary = Self.summary(parameters)
            }
        }
        if let result = update.result {
            tool.state = result.status == "success" ? .done : .failed
            tool.result = result.message ?? result.outputs.flatMap(Self.text)
        } else if subtype == "error" {
            tool.state = .failed
            tool.result = update.message
        }
        tools[update.uuid] = tool
    }

    private func merge(_ update: CodeExecutionUpdate, into tools: inout [String: LiveTool]) {
        guard let id = update.executionId, update.toolUuid == nil else { return }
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

    private func artifact(_ part: MessagePart, message: String, contents: inout [String: String]) -> LiveArtifact {
        let identifier = part.identifier ?? part.id
        var content = part.text
        var complete = part.complete
        if let edits = part.edits, part.operation?.known == .update {
            if var base = contents[identifier] {
                for edit in edits {
                    if let found = base.range(of: edit.old) { base.replaceSubrange(found, with: edit.new) }
                }
                content = base
            } else {
                content = edits.map(\.new).joined(separator: "\n")
                complete = false
            }
        } else if part.operation?.known == .update, content.isEmpty {
            content = contents[identifier] ?? ""
        }
        if part.deleted == true { content = "" }
        contents[identifier] = content
        return LiveArtifact(id: "\(message)/\(part.id)", title: part.title ?? identifier, kind: part.artifactType ?? "code",
                            language: part.language, content: content, complete: complete)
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
        card.fields = ask.fields.map(Self.field)
        let accepts = ask.actions.indices.filter { ask.actions[$0].action.known == .accept }
        // The narrowest yes stands out.
        let primary = accepts.first { ask.actions[$0].content?["scope"]?.string == "once" } ?? accepts.last
        card.actions = ask.actions.enumerated().map { i, a in
            LiveAction(id: String(i), label: a.label, help: a.help,
                       role: a.action.known == .accept ? (i == primary ? .primary : .allow) : .deny)
        }
        card.status = answering.contains(ask.id) ? .sending : .open
        return card
    }

    static func field(_ f: ApprovalField) -> LiveField {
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
        field.description = f.description
        field.required = f.required
        switch f.default {
        case .string(let v)?: field.initial = [v]
        case .bool(let v)?: field.initial = [v ? "true" : "false"]
        case .int(let v)?: field.initial = [String(v)]
        case .number(let v)?: field.initial = [String(v)]
        case .array(let v)?: field.initial = v.compactMap(\.string)
        default: break
        }
        return field
    }

    /// What an answer sends: the action's own values and what was filled in, typed by field.
    static func answer(_ ask: Approval, action index: Int, values: [String: [String]]) -> (action: String, content: [String: JSONValue]?)? {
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
                    else if let d = Double(trimmed.replacingOccurrences(of: ",", with: ".")) { content[f.name] = .number(d) }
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
