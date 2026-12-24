import CereaCore
import Foundation

/// `LiveState` to the screens' values, one to one, and the words for the engine's codes.
struct LiveMapping {
    /// The files and pictures on screen, by id, for "open" and "save".
    var files: [String: LiveFile] = [:]

    func phase(_ phase: LivePhase) -> Phase {
        switch phase {
        case .setup(let setup):
            .setup(SetupState(address: setup.address, checking: setup.checking, problem: setup.problem.map(problem),
                              certificate: setup.certificate.map(certificate), canReturn: setup.canReturn))
        case .signingIn(let server): .signingIn(server: server)
        case .signedIn: .signedIn
        }
    }

    private func certificate(_ certificate: LiveCertificate) -> CertificateState {
        CertificateState(host: certificate.port == 443 ? certificate.host : "\(certificate.host):\(certificate.port)",
                         fingerprint: ServerTrust.shown(certificate.fingerprint), changed: certificate.previous != nil,
                         previous: certificate.previous.map(ServerTrust.shown), fault: certificate.fault)
    }

    private func problem(_ problem: LiveSetupProblem) -> SetupProblem {
        switch problem {
        case .invalidAddress: .invalidAddress
        case .unreachable: .unreachable
        case .notCerea: .notCerea
        case .needsUpdate: .needsUpdate
        case .insecure: .insecure
        case .badCertificate: .badCertificate
        case .otherAddress: .otherAddress
        case .signInRefused: .signInRefused
        case .signInTimedOut: .signInTimedOut
        case .signInFailed: .signInFailed
        case .storage: .storage
        case .signInEnded: .signInEnded
        case .otherAccount: .otherAccount
        case .removedHereOnly: .removedHereOnly
        case .signOutFailed: .signOutFailed
        }
    }

    func connection(_ connection: LiveConnection) -> Connection {
        switch connection {
        case .online: .online
        case .connecting: .connecting
        case .offline: .offline
        }
    }

    // MARK: Sidebar

    func sidebar(_ sidebar: LiveSidebar) -> SidebarState {
        var out = SidebarState()
        out.phase = switch sidebar.phase {
        case .loading: .loading
        case .loaded: .loaded
        case .failed: .failed
        }
        out.projects = sidebar.projects.map { ProjectState(id: $0.id, name: $0.name) }
        out.chats = sidebar.chats.map(row)
        out.hasMore = sidebar.hasMore
        out.results = sidebar.results.map { $0.map(row) }
        return out
    }

    private func row(_ row: LiveChatRow) -> ChatRowState {
        let mark: ChatRowState.Mark = switch row.mark {
        case .none: .none
        case .live: .live
        case .waiting: .waiting
        }
        return ChatRowState(id: row.id, title: row.title.isEmpty ? L("New Chat") : row.title,
                            projectID: row.projectID, updated: row.updated, mark: mark)
    }

    // MARK: Transcript

    mutating func transcript(_ transcript: LiveTranscript) -> TranscriptState {
        var out = TranscriptState()
        out.phase = switch transcript.phase {
        case .loading: .loading
        case .failed: .failed
        case .ready: .ready
        }
        out.hasEarlier = transcript.hasEarlier
        out.loadingEarlier = transcript.loadingEarlier
        out.earlierFailed = transcript.earlierFailed
        out.chat = transcript.chatID
        out.messages = transcript.messages.map { message($0) }
        return out
    }

    private mutating func message(_ message: LiveMessage) -> MessageState {
        var out = MessageState(id: message.id, role: message.role == .user ? .user : .assistant,
                               blocks: message.blocks.map { block($0) })
        out.time = message.time
        out.model = message.model
        out.branch = message.branch.map { BranchState(index: $0.index, count: $0.count) }
        out.streaming = message.streaming
        out.retryBlocked = message.retryBlocked
        return out
    }

    private mutating func block(_ block: LiveBlock) -> BlockState {
        switch block {
        case .markdown(let text): return .markdown(text)
        case .reasoning(let text, let running): return .reasoning(ReasoningState(text: text, running: running))
        case .tool(let tool): return .tool(self.tool(tool))
        case .images(let images):
            return .images(images.map { file in
                files[file.id] = file
                return ImageState(id: file.id, name: file.name, data: file.thumbnail, available: file.ref != nil)
            })
        case .files(let list):
            return .files(list.map { file in
                files[file.id] = file
                return FileState(id: file.id, name: file.name, detail: detail(file), available: file.ref != nil)
            })
        case .subAgent(let agent):
            return .subAgent(SubAgentState(id: agent.id, title: agent.title, state: run(agent.state),
                                           steps: agent.steps.map { self.tool($0) }, report: agent.report))
        case .task(let task):
            return .task(TaskCardState(id: task.id, title: task.title, state: run(task.state), detail: task.detail))
        case .artifact(let artifact):
            return .artifact(ArtifactState(id: artifact.id, title: artifact.title, kind: artifact.kind,
                                           language: artifact.language, content: artifact.content, complete: artifact.complete))
        case .ask(let ask): return self.ask(ask)
        case .failure(let reason, let canRetry):
            return .failure(FailureState(reason: reason.isEmpty ? L("No reason was given.") : reason, canRetry: canRetry))
        case .notSent(let problem):
            return .failure(FailureState(reason: Self.words(problem), canRetry: true, title: L("Not sent")))
        case .stopped: return .stopped
        case .compaction(let running): return .compaction(running: running)
        }
    }

    private func run(_ run: LiveRun) -> RunState {
        switch run {
        case .running: .running
        case .waiting: .waiting
        case .done: .done
        case .failed: .failed
        }
    }

    private func tool(_ tool: LiveTool) -> ToolCallState {
        ToolCallState(id: tool.id, name: tool.name, state: run(tool.state), summary: tool.summary,
                      arguments: tool.arguments, result: tool.result)
    }

    private func detail(_ file: LiveFile) -> String {
        if file.withheld { return L("Withheld") }
        if file.ref == nil { return L("Not available") }
        return file.size.map { Self.bytes($0) } ?? file.mime
    }

    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    // MARK: Asks

    private func ask(_ ask: LiveAsk) -> BlockState {
        let status: AskStatus = switch ask.status {
        case .open: .open
        case .sending: .sending
        case .answered(.allowed): .answered(L("Allowed"))
        case .answered(.denied): .answered(L("Denied"), denied: true)
        case .answered(.answered): .answered(L("Answered"))
        case .answered(.cancelled): .answered(L("Cancelled"))
        case .expired: .expired
        }
        let actions = ask.actions.map {
            ActionState(id: $0.id, label: $0.label, help: $0.help,
                        role: $0.role == .deny ? .deny : $0.role == .primary ? .primary : .allow)
        }
        let facts = ask.facts.compactMap { $0.count == 2 ? FactState(label: $0[0], value: $0[1]) : nil }
        let by = ask.source
        let risks = ask.risks.map { RiskState($0.label, warns: $0.warns) }
        if ask.fields.isEmpty {
            return .approval(ApprovalState(id: ask.id, title: ask.title, askedBy: by, notes: ask.notes, facts: facts,
                                           risks: risks, message: ask.message, arguments: ask.arguments, url: ask.url,
                                           picture: ask.picture, actions: actions, expires: ask.expires, status: status))
        }
        // The server may give one sentence as title, message and field help: it is shown once.
        let fields = ask.fields.map(field).map { field in
            var field = field
            if field.help == ask.title || field.help == ask.message { field.help = nil }
            return field
        }
        var question = QuestionState(id: ask.id, title: ask.title, askedBy: by,
                                     message: ask.message == ask.title ? nil : ask.message, url: ask.url,
                                     fields: fields, actions: actions, status: status)
        question.notes = ask.notes
        question.facts = facts
        question.risks = risks
        question.arguments = ask.arguments
        question.expires = ask.expires
        question.picture = ask.picture
        return .question(question)
    }

    private func field(_ field: LiveField) -> FieldState {
        let kind: FieldState.Kind = switch field.kind {
        case .text: .text(placeholder: "")
        case .number(let integer): .text(placeholder: integer ? L("Whole number") : L("Number"))
        case .toggle: .toggle
        case .choice(let options, let multiple, let other):
            .choice(options: options.map { OptionState(value: $0.value, label: $0.label, help: $0.description) },
                    multiple: multiple, other: other)
        }
        return FieldState(id: field.id, label: field.label, kind: kind, required: field.required,
                          help: field.description, initial: field.initial)
    }

    // MARK: Composer

    func composer(_ composer: LiveComposer) -> ComposerState {
        var out = ComposerState()
        out.models = composer.models.map { ModelState(id: $0.id, name: $0.name, detail: $0.detail, efforts: $0.efforts) }
        out.modelID = composer.modelID
        out.effort = composer.effort
        out.connectors = composer.connectors.map {
            ConnectorState(id: $0.id, name: $0.name, on: $0.on, needsSignIn: $0.needsSignIn, locked: $0.locked)
        }
        out.attachments = composer.attachments.map { a in
            var detail = Self.bytes(a.size)
            if let sent = a.sent, a.size > 0 {
                let percent = String(min(100, sent * 100 / a.size))
                detail = sent >= a.size ? L("Processing…") : L("Uploading, \(percent)%")
            }
            return AttachmentState(id: a.id, name: a.name, detail: detail, thumbnail: a.thumbnail,
                                   failed: a.failed.map(Self.words), uploading: a.sent != nil && a.failed == nil)
        }
        out.streaming = composer.streaming
        return out
    }

    // MARK: Words

    static func words(_ problem: LiveProblem) -> String {
        switch problem {
        case .offline: L("The server didn't answer. Check your connection.")
        case .replyRunning: L("A reply is still being written. Wait or stop it first.")
        case .tooLarge: L("The file is too large.")
        case .unsupportedFile: L("This type of file isn't supported.")
        case .rateLimited: L("Too many messages. Wait a moment.")
        case .limitReached: L("You reached a usage limit.")
        case .gone: L("It is no longer there.")
        case .fileWithheld: L("The file is withheld.")
        case .alreadyAnswered: L("It was already answered.")
        case .modelGone: L("This chat's model is gone. Choose another.")
        case .chatChanged: L("The chat changed. Send it again.")
        case .server(let text): text
        case .other: L("Something went wrong.")
        }
    }

    static func words(_ notice: LiveNotice) -> String {
        let what = switch notice.what {
        case .rename: L("Couldn't rename the chat.")
        case .move: L("Couldn't move the chat.")
        case .delete: L("Couldn't delete the chat.")
        case .answer: L("Couldn't send your answer.")
        case .stop: L("Couldn't stop the reply.")
        case .open: L("Couldn't open the file.")
        case .download: L("Couldn't save the file.")
        case .attach: L("Couldn't attach the file.")
        case .model: L("Couldn't change the model.")
        case .connector: L("Couldn't change the connector.")
        case .search: L("Couldn't search.")
        case .chatDeleted: L("This chat was deleted.")
        }
        if notice.what == .chatDeleted { return what }
        return what + " " + words(notice.problem)
    }
}
