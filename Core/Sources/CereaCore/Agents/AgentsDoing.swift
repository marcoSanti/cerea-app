#if os(macOS) || os(Linux)
import Foundation

/// A session that was asked for and may have been made.
struct UnsureStart {
    var computer: String
    var folder: String
    var engine: String
    var title: String?
    /// The sessions there before it was asked for.
    var before: Set<String>
}

/// A session's permissions between the user's choices and the computer's answers.
struct PermissionRequests {
    /// The last request, done when it is answered. They go one after another.
    var last: Task<Void, Never>?
    private var made = 0
    private var answered = 0
    /// The last the computer is known to have, to go back to.
    var confirmed: Open<AgentPermissionWire>?
    /// Chosen and not answered: what the next message waits for.
    var choice: AgentPermissions?
    /// An answer did not come, so the computer may have something else than `confirmed`. Until a request
    /// succeeds, or a read shows what it has, every message sets this first: the stricter of the last
    /// choice and what was there before.
    private(set) var floor: AgentPermissions?
    /// Requests without an answer since then, and what the last of them asked for.
    private var doubts = 0
    private var doubtful: AgentPermissionWire?
    /// The computer has no permissions setting, and a message was held to say so.
    var noSetting = false

    /// Whether something here would be lost with the session's view.
    var open: Bool { answered != made || choice != nil || doubts > 0 }

    /// The number of a new request. `shown` is the computer's own while none is under way.
    mutating func begin(shown: Open<AgentPermissionWire>?) -> Int {
        if answered == made { confirmed = shown }
        made += 1
        return made
    }

    /// Whether no later one was made: only that one's answer says where the session stands.
    mutating func end(_ number: Int) -> Bool {
        answered = number
        return number == made
    }

    /// The last request with an answer, while none is under way: for a read that starts now.
    var mark: Int? { answered == made ? answered : nil }

    mutating func taken(_ wire: AgentPermissionWire) {
        confirmed = Open(wire)
        doubts = 0
        floor = nil
    }

    mutating func doubt(_ wire: AgentPermissionWire) {
        doubts += 1
        doubtful = wire
    }

    /// After a last request that failed, or may have. `stricter` is of what it asked for and `confirmed`;
    /// one that a message made does not loosen what the user's choice left.
    mutating func keep(_ stricter: AgentPermissions, byMessage: Bool) {
        guard doubts > 0 else { return }
        if byMessage, let floor, stricter.isLooser(than: floor) { return }
        floor = stricter
    }

    /// A read that started at `mark` came back. The same as before settles nothing: the change may still
    /// be on its way. Nor does an earlier one of several. Returns whether the doubt is over.
    mutating func seen(_ shown: Open<AgentPermissionWire>?, since mark: Int?) -> Bool {
        guard doubts > 0, let mark, mark == self.mark, let shown, shown != confirmed,
              doubts == 1 || shown.known == doubtful else { return false }
        confirmed = shown
        doubts = 0
        floor = nil
        return true
    }
}

extension AgentsSpace {
    // MARK: Sending

    static func sendProblem(_ error: any Error) -> LiveProblem {
        if let error = error as? SignInError {
            if case .unavailable = error { return .offline }
            return .other
        }
        guard let error = error as? APIError else { return .other }
        switch error.code.known {
        case .computer_offline, .computer_did_not_answer, .unavailable: return .offline
        case .body_too_large, .file_too_large: return .tooLarge
        case .rate_limited: return .rateLimited
        default: return error.detail.isEmpty ? .other : .server(error.detail)
        }
    }

    /// The view a message can be written into: nil where none can.
    func writable(_ ref: AgentRef) -> SessionView? {
        guard !closed, !lapsed, let view = views[ref], !view.gone, view.parent == nil,
              (record(ref) ?? view.record)?.parentId == nil else { return nil }
        return view
    }

    /// `attaching` false: without the files of the message box, which stay there.
    func send(_ text: String, to ref: AgentRef, attaching: Bool = true) -> Bool {
        guard let view = writable(ref),
              !attaching || view.attachments.allSatisfy({ $0.ready && $0.failed == nil }),
              // The server takes no message of files alone.
              !text.allSatisfy(\.isWhitespace) else { return false }
        let attached = attaching ? view.attachments : []
        let files = attached.map { LiveFile(id: $0.id, name: $0.name, mime: $0.type, size: $0.size) }
        var pending = AgentPendingSend(id: UUID().uuidString.lowercased(), text: text, files: files,
                                       uploads: attached.compactMap(\.uploadID))
        pending.attached = attached
        // One written while permissions are being set, or after a message that was held for them,
        // waits for them too.
        let held = view.pending.last { $0.needs != nil && (!$0.posted || $0.problem != nil) }
        // But never for more than the screen shows: that was not taken, and this one was written since.
        let shown = Self.permissions((record(ref) ?? view.record)?.permissions?.known)
        let inherited = held?.needs.flatMap { needs in shown.map { needs.isLooser(than: $0) } == true ? nil : needs }
        // One kept from before the session named any.
        if view.permissions.mark != nil, let shown, view.permissions.choice?.isLooser(than: shown) == true {
            view.permissions.choice = nil
        }
        if !lacksSetting(view) {
            pending.needs = view.permissions.choice ?? inherited
            pending.doubtful = view.permissions.choice == nil && inherited != nil && held?.doubtful == true
        }
        // Sent: the files the app made for this are no longer needed, their uploads are.
        for attachment in attached where attachment.temporary {
            try? FileManager.default.removeItem(at: attachment.file)
        }
        if attaching { view.attachments = [] }
        view.pending.append(pending)
        deliver(pending.id, in: view)
        changed()
        return true
    }

    /// One after another, in the order they were written.
    private func deliver(_ id: String, in view: SessionView) {
        let previous = view.sending
        view.sending = Task { [weak self, weak view] in
            await previous?.value
            guard let self, let view, !closed else { return }
            await post(id, view)
        }
    }

    /// `unsure` nil leaves what is known of whether it arrived.
    private func set(_ id: String, _ view: SessionView, problem: LiveProblem, unsure: Bool? = nil) {
        guard let i = view.pending.firstIndex(where: { $0.id == id }) else { return }
        view.pending[i].problem = problem
        if let unsure { view.pending[i].unsure = unsure }
        changed()
    }

    /// The name and arguments of `/name arguments`.
    static func command(_ text: String) -> (name: String, arguments: String)? {
        guard text.hasPrefix("/") else { return nil }
        let rest = text.dropFirst()
        let name = String(rest.prefix { !$0.isWhitespace })
        return (name, String(rest.dropFirst(name.count).drop { $0.isWhitespace }))
    }

    private static func confirmationsKey(_ computer: String) -> String { "agentCommands/" + computer }

    /// The templates the user has allowed to run on a computer, by command name.
    private func confirmations(_ computer: String) -> [String: String] {
        engine.env.preferences.string(Self.confirmationsKey(computer))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
    }

    func confirmCommand(_ id: String, of ref: AgentRef) {
        guard !lapsed, let view = views[ref], let i = view.pending.firstIndex(where: { $0.id == id }),
              let command = view.pending[i].confirm else { return }
        var all = confirmations(ref.computer)
        all[command.name] = command.templateHash ?? ""
        if let data = try? JSONEncoder().encode(all) {
            engine.env.preferences.set(String(decoding: data, as: UTF8.self),
                                       forKey: Self.confirmationsKey(ref.computer))
        }
        view.pending[i].confirm = nil
        deliver(id, in: view)
        changed()
    }

    func cancelCommand(_ id: String, of ref: AgentRef) -> String? {
        guard let view = views[ref], let i = view.pending.firstIndex(where: { $0.id == id && $0.confirm != nil }) else {
            return nil
        }
        let pending = view.pending.remove(at: i)
        view.attachments = pending.attached + view.attachments
        changed()
        return pending.text
    }

    /// The message, once what it needs is set, by the last choice made. Nil when it is not to go.
    private func cleared(_ id: String, _ view: SessionView) async -> AgentPendingSend? {
        while true {
            await view.permissions.last?.value
            // Held meanwhile: it says why, and waits for the user.
            guard !closed, let pending = view.pending.first(where: { $0.id == id }), pending.problem == nil else { return nil }
            guard !lapsed else {
                set(id, view, problem: .other)
                return nil
            }
            let floor = lacksSetting(view) ? nil : view.permissions.floor
            guard let wanted = pending.needs ?? floor else { return pending }
            if pending.needs == nil, let i = view.pending.firstIndex(where: { $0.id == id }) {
                view.pending[i].needs = wanted
                view.pending[i].doubtful = true
            }
            guard let done = await ask(wanted, of: view, for: id).value else { return nil }
            switch done {
            case .success: refreshTree(view.ref.computer)
            case .failure(let error):
                show(.setting, error: error)
                refreshTree(view.ref.computer)
                readDetail(view)
            }
        }
    }

    private func post(_ id: String, _ view: SessionView) async {
        guard view.pending.contains(where: { $0.id == id && $0.confirm == nil }), !view.has(id) else { return }
        let client = client, ref = view.ref
        var command: (name: String, arguments: String, templateHash: String?)?
        repeat {
            guard let pending = await cleared(id, view) else { return }
            command = nil
            guard let typed = Self.command(pending.text) else { break }
            var known = view.commands?.first { $0.name == typed.name }
            // A name that is not held may be new.
            if known == nil {
                switch await attempt({ try await client.agentCommands(ref) }) {
                case .success(let commands): view.commands = commands
                case .failure(let error):
                    // An engine without commands takes it as words.
                    if (error as? APIError)?.code.known == .not_supported_by_computer {
                        view.commands = []
                    } else {
                        // A command must not go as words.
                        set(id, view, problem: Self.sendProblem(error))
                        return show(.send, error: error)
                    }
                case nil: return
                }
                known = view.commands?.first { $0.name == typed.name }
            }
            if let known {
                if known.needsWord, confirmations(ref.computer)[known.name] != known.templateHash ?? "" {
                    guard let i = view.pending.firstIndex(where: { $0.id == id }) else { return }
                    view.pending[i].confirm = known
                    return changed()
                }
                command = (typed.name, typed.arguments, known.templateHash)
            }
            // Permissions may have been chosen while the list was read.
        } while view.pending.contains { $0.id == id && ($0.needs != nil || $0.problem != nil) }
        // Withdrawn meanwhile.
        guard let i = view.pending.firstIndex(where: { $0.id == id }) else { return }
        view.pending[i].posted = true
        let pending = view.pending[i], run = command
        // A new message ends what an undo could be taken back to.
        view.undone = false
        let sent = await attempt {
            try await client.sendToAgent(ref, text: run == nil ? pending.text : nil, command: run, messageID: id,
                                         uploads: pending.uploads)
        }
        // It may have changed since it was read, and running one can change others.
        if run != nil { view.commands = nil }
        switch sent {
        case .success: break
        case .failure(let error):
            guard Self.unsure(error) else {
                if let i = view.pending.firstIndex(where: { $0.id == id }) { view.pending[i].posted = false }
                set(id, view, problem: Self.sendProblem(error), unsure: false)
                return show(.send, error: error)
            }
            // It may have arrived: look before saying that it did not.
            guard await !arrived(id, view, waits: [2, 4, 8]), !closed else { return }
            guard view.pending.contains(where: { $0.id == id }) else { return }
            set(id, view, problem: .offline, unsure: true)
            show(.send, .unsure)
        case nil: return
        }
        changed()
    }

    private func arrived(_ id: String, _ view: SessionView, waits: [TimeInterval]) async -> Bool {
        let client = client, ref = view.ref
        for wait in waits {
            try? await pacing.sleep(wait)
            guard !closed, !lapsed else { return false }
            if view.has(id) || !view.pending.contains(where: { $0.id == id }) { return true }
            if case .success(let page)? = await attempt({ try await client.agentMessages(ref, limit: 30) }),
               page.items.contains(where: { $0.messageId == id }) {
                // The stream brings it; until then what was typed stays.
                return true
            }
        }
        return view.has(id)
    }

    func retry(_ id: String, of ref: AgentRef) {
        guard !lapsed, let view = views[ref], let i = view.pending.firstIndex(where: { $0.id == id }),
              view.pending[i].problem != nil else { return }
        view.pending[i].problem = nil
        // A choice made from here on is what it goes under.
        view.pending[i].posted = false
        // The user was told that there is no setting, and sends it all the same.
        if lacksSetting(view) { view.pending[i].needs = nil }
        let unsure = view.pending[i].unsure
        changed()
        let previous = view.sending
        view.sending = Task { [weak self, weak view] in
            await previous?.value
            guard let self, let view, !closed else { return }
            if unsure, await arrived(id, view, waits: [0]) {
                // It is there: nothing holds it any more.
                if let i = view.pending.firstIndex(where: { $0.id == id }) {
                    view.pending[i].problem = nil
                    view.pending[i].needs = nil
                    view.pending[i].posted = true
                    changed()
                }
                return
            }
            await post(id, view)
        }
    }

    func withdraw(_ id: String, of ref: AgentRef) {
        guard let view = views[ref] else { return }
        // One that was not sent is only forgotten.
        if let i = view.pending.firstIndex(where: { $0.id == id && $0.problem != nil && !$0.unsure }) {
            view.pending.remove(at: i)
            return changed()
        }
        view.withdrawn.insert(id)
        view.pending.removeAll { $0.id == id }
        changed()
        let client = client
        Task { [weak self, weak view] in
            let done = await self?.attempt { try await client.withdrawFromAgent(ref, messageID: id) }
            guard let self, let view, case .failure(let error)? = done,
                  (error as? APIError)?.code.known != .not_found else { return }
            view.withdrawn.remove(id)
            show(.withdraw, error: error)
        }
    }

    func stop(_ ref: AgentRef) {
        let client = client
        Task { [weak self] in
            guard let self, case .failure(let error)? = await attempt({ try await client.stopAgent(ref) }) else { return }
            show(.stop, error: error)
        }
    }

    // MARK: Attachments

    func attach(_ files: [URL], temporary: Bool, to ref: AgentRef) {
        guard !closed, !lapsed, let view = views[ref], view.parent == nil else { return }
        for url in files {
            let type = engine.env.mimeType(url)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
            let attachment = PendingFile(file: url, name: url.lastPathComponent, type: type, size: size ?? 0,
                                         temporary: temporary)
            if type.hasPrefix("image/"), let size, size <= 4 << 20 { attachment.thumbnail = try? Data(contentsOf: url) }
            if size == nil { attachment.failed = .other; show(.attach, .other) }
            view.attachments.append(attachment)
            guard attachment.failed == nil else { continue }
            let signIn = signIns
            attachment.upload(client: client, pacing: pacing, closed: { [weak self] in self?.closed ?? true },
                              changed: { [weak self] in self?.changed() },
                              problem: { [weak self] error in
                                  self?.act(on: error, signIn: signIn)
                                  return Self.sendProblem(error)
                              })
        }
        changed()
    }

    func removeAttachment(_ id: String, of ref: AgentRef) {
        guard let view = views[ref], let found = view.attachments.first(where: { $0.id == id }) else { return }
        view.attachments.removeAll { $0.id == id }
        view.drop(found)
        if let upload = found.uploadID {
            let client = client
            Task { try? await client.cancelUpload(upload) }
        }
        changed()
    }

    // MARK: Approvals

    func answer(_ askID: String, action: String, values: [String: [String]], of ref: AgentRef) {
        let view = views[ref]
        // From the session's screen, or from its card in a chat.
        guard !lapsed, view != nil || watched.contains(ref),
              view?.answering.contains(askID) != true, !cardAnswering.contains(askID) else { return }
        guard let ask = asks[ref.computer]?.first(where: { Self.askID($0) == askID }) else {
            show(.answer, .alreadyAnswered)
            return refreshAsks(ref.computer)
        }
        // Only what was on the card is sent.
        guard let index = Int(action.prefix { $0 != "#" }), ask.card.actions.indices.contains(index),
              Self.actionID(ask.card, index) == action,
              let send = TranscriptBuilder.answer(ask.card, action: index, values: values) else {
            show(.answer, .askChanged)
            return refreshAsks(ref.computer)
        }
        if let view { view.answering.insert(askID) } else { cardAnswering.insert(askID) }
        changed()
        let client = client
        let asker = AgentRef(computer: ask.computerId, agent: ask.agentId)
        Task { [weak self, weak view] in
            let done = await self?.attempt {
                try await client.answerAgentAsk(asker, ask: ask.id, action: send.action, content: send.content)
            }
            guard let self else { return }
            view?.answering.remove(askID)
            cardAnswering.remove(askID)
            @MainActor func gone() { asks[ref.computer]?.removeAll { Self.askID($0) == askID } }
            switch done {
            case .success:
                var card = ask.card
                card.id = askID
                card.messageId = view?.fold.messages.last { $0.message.role.known == .assistant }?.id ?? "asks"
                let answer: LiveAnswer = send.action != "accept" ? (send.action == "decline" ? .denied : .cancelled)
                    : ask.card.fields.isEmpty ? .allowed : .answered
                view?.answered.append((card, answer))
                // Also where the session's view is held: the card shows only what is kept for it.
                if watched.contains(ref) { cardAnswered[ref, default: []].append((card, answer)) }
                gone()
            case .failure(let error):
                switch (error as? APIError)?.code.known {
                case .already_answered, .not_found, .gone: gone(); show(.answer, .alreadyAnswered)
                default: show(.answer, error: error)
                }
            case nil: break
            }
            refreshAsks(ref.computer)
            changed()
        }
    }

    // MARK: Settings

    private func edit(_ ref: AgentRef, _ body: (inout AgentRecord) -> Void) {
        if var record = trees[ref.computer]?.agents[ref.agent] { body(&record); trees[ref.computer]?.agents[ref.agent] = record }
        if var record = views[ref]?.record { body(&record); views[ref]?.record = record }
    }

    /// Shown at once, and taken back when the computer does not take it.
    func change(_ ref: AgentRef, _ field: String, _ value: JSONValue, what: AgentsNotice.What,
                        _ apply: @escaping (inout AgentRecord) -> Void,
                        undo: @escaping (inout AgentRecord, AgentRecord) -> Void) {
        guard !lapsed, let before = record(ref) ?? views[ref]?.record else { return }
        edit(ref, apply)
        changed()
        let client = client
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await client.updateAgent(ref, field: field, value: value) }) {
            case .success: break
            case .failure(let error):
                edit(ref) { undo(&$0, before) }
                show(what, error: error)
            case nil: return
            }
            refreshTree(ref.computer)
            if let view = views[ref] { readDetail(view) }
            changed()
        }
    }

    func rename(_ ref: AgentRef, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        change(ref, "name", .string(title), what: .rename, { $0.title = title }, undo: { $0.title = $1.title })
    }

    static func wire(_ permissions: AgentPermissions) -> AgentPermissionWire {
        switch permissions {
        case .plan: .deny
        case .ask: .ask
        case .auto: .auto
        case .allow: .allow
        }
    }

    func setPermissions(_ permissions: AgentPermissions, of ref: AgentRef) {
        guard !lapsed, let view = views[ref], let before = record(ref) ?? view.record else { return }
        let lacking = lacksSetting(view)
        if !lacking { view.permissions.choice = permissions }
        // Whatever goes, or goes again, goes under this choice, not an earlier one. Where there is no
        // setting, only what still waits for one is told.
        for i in view.pending.indices where !lacking || view.pending[i].needs != nil {
            view.pending[i].needs = permissions
            view.pending[i].doubtful = false
        }
        let asked = ask(permissions, of: view, for: nil)
        // A computer that names none is not shown as having taken one.
        if before.permissions != nil { edit(ref) { $0.permissions = Open(Self.wire(permissions)) } }
        changed()
        Task { [weak self] in
            guard let done = await asked.value, let self else { return }
            if case .failure(let error) = done { show(.setting, error: error) }
            refreshTree(ref.computer)
            readDetail(view)
            changed()
        }
    }

    /// What a session has was read, by a read that started at `mark`.
    func permissionsSeen(_ view: SessionView, _ record: AgentRecord, since mark: Int?) {
        guard view.permissions.seen(record.permissions, since: mark) else { return }
        // What waited only because it was not known, or for what is there now.
        let shown = Self.permissions(record.permissions?.known)
        for i in view.pending.indices where view.pending[i].doubtful || view.pending[i].needs == shown {
            view.pending[i].needs = nil
            view.pending[i].doubtful = false
        }
    }

    /// Whether the computer has said that it cannot set permissions, and the user was told.
    private func lacksSetting(_ view: SessionView) -> Bool {
        view.permissions.noSetting && (record(view.ref) ?? view.record)?.permissions == nil
    }

    /// Asks the computer for permissions, one request after another, so that it ends with the last
    /// choice. Before the task ends, the messages that waited are free or held: all of them for a
    /// choice made in the session (`only` nil), else the one that asked. Nil when the account is gone.
    private func ask(_ wanted: AgentPermissions, of view: SessionView,
                     for only: String?) -> Task<Result<Void, any Error>?, Never> {
        let previous = view.permissions.last
        let number = view.permissions.begin(shown: (record(view.ref) ?? view.record)?.permissions)
        let client = client, ref = view.ref, wire = Self.wire(wanted)
        let task = Task { [weak self] () -> Result<Void, any Error>? in
            await previous?.value
            guard let self else { return nil }
            let done = await attempt({
                try await client.updateAgent(ref, field: "permissions", value: .string(wire.rawValue))
            })
            // Before the messages that wait are free: they are for the mode that goes with it.
            if case .success = done { await follow(wanted, view) }
            let newest = view.permissions.end(number)
            switch done {
            case .success: view.permissions.taken(wire)
            case .failure(let error): if Self.unsure(error) { view.permissions.doubt(wire) }
            case nil: break
            }
            // An earlier answer changes nothing: the last choice is still to be answered.
            guard newest else { return done }
            // What was not taken is not shown.
            if let confirmed = view.permissions.confirmed { edit(ref) { $0.permissions = confirmed } }
            switch done {
            case .success:
                view.permissions.choice = nil
                for i in view.pending.indices where view.pending[i].needs == wanted { view.pending[i].needs = nil }
            case .failure(let error):
                view.permissions.choice = nil
                notTaken(wanted, view, error, only: only)
                let had = Self.permissions(view.permissions.confirmed?.known)
                let stricter = had.map { wanted.isLooser(than: $0) ? $0 : wanted } ?? wanted
                // More than it had, and not taken: what waits goes under what is shown.
                if only == nil, stricter != wanted {
                    for i in view.pending.indices where view.pending[i].needs == wanted { view.pending[i].needs = nil }
                }
                view.permissions.keep(stricter, byMessage: only != nil)
                // Nothing on screen would say that it was not taken: the next message asks for it again.
                if had == nil, !view.permissions.noSetting, wanted == .plan || wanted == .ask {
                    view.permissions.choice = wanted
                }
            case nil: return nil
            }
            changed()
            return done
        }
        view.permissions.last = Task { _ = await task.value }
        return task
    }

    /// The permissions are set: `plan` runs under Plan and `build` otherwise, as on the web.
    private func follow(_ permissions: AgentPermissions, _ view: SessionView) async {
        let client = client, ref = view.ref
        let modes = view.modes.map { AgentChoice(id: $0.id, name: $0.label) }
        guard let record = record(ref) ?? view.record, view.parent == nil,
              let mode = AgentModes.toFollow(permissions, current: record.modeId, of: modes) else { return }
        switch await attempt({ try await client.updateAgent(ref, field: "mode", value: .string(mode)) }) {
        // Not over an agent picked meanwhile.
        case .success: edit(ref) { if $0.modeId.map(AgentModes.driven.contains) ?? true { $0.modeId = mode } }
        case .failure(let error): show(.setting, error: error)
        case nil: break
        }
    }

    private func notTaken(_ wanted: AgentPermissions, _ view: SessionView, _ error: any Error, only: String?) {
        func waiting(_ pending: AgentPendingSend) -> Bool {
            pending.problem == nil && !pending.posted && pending.confirm == nil
        }
        let record = record(view.ref) ?? view.record
        // No setting to hold the agent to: said once, and then the user decides.
        if (error as? APIError)?.code.known == .not_supported_by_computer, let record, record.permissions == nil {
            // They go on needing it: the computer may have the setting by the next try.
            for i in view.pending.indices where view.pending[i].needs != nil && waiting(view.pending[i]) {
                view.pending[i].problem = .noPermissionsSetting
                view.permissions.noSetting = true
            }
            // Nothing to say it on yet: the next message says it.
            view.permissions.choice = view.permissions.noSetting ? nil : wanted
            return
        }
        var problem = Self.sendProblem(error)
        if error is APIError, problem != .offline, problem != .rateLimited { problem = .permissionsNotSet }
        for i in view.pending.indices where view.pending[i].needs == wanted {
            if only.map({ $0 == view.pending[i].id }) ?? waiting(view.pending[i]) { view.pending[i].problem = problem }
        }
    }

    func setModel(_ id: String, of ref: AgentRef) {
        change(ref, "model", .string(id), what: .setting, { $0.modelId = id }, undo: { $0.modelId = $1.modelId })
    }

    func setEffort(_ effort: String?, of ref: AgentRef) {
        change(ref, "effort", effort.map(JSONValue.string) ?? .null, what: .setting, { $0.effort = effort },
               undo: { $0.effort = $1.effort })
    }

    func delete(_ ref: AgentRef) {
        guard !lapsed else { return }
        let client = client
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await client.deleteAgent(ref) }) {
            case .success: break
            case .failure(let error): return show(.delete, error: error)
            case nil: return
            }
            forget(ref)
            refreshTree(ref.computer)
            changed()
        }
    }

    /// A session that is deleted: it leaves the lists and the screen.
    func forget(_ ref: AgentRef) {
        trees[ref.computer]?.agents[ref.agent] = nil
        if openRef == ref { openRef = nil; closeChanges() }
        if besideRef == ref { besideRef = nil }
        views[ref]?.close()
        views[ref] = nil
    }

    // MARK: Changes

    func closeChanges() {
        changesNumber += 1
        changes = nil
        changesRef = nil
    }

    func showChanges(_ scope: AgentChanges.Scope?) {
        guard let scope, let ref = openRef, !lapsed else {
            closeChanges()
            return changed()
        }
        var next = AgentChanges()
        next.scope = scope
        // The same ones read again stay while they are.
        if let changes, changesRef == ref, changes.scope == scope, changes.phase == .ready { next = changes }
        changes = next
        changesRef = ref
        changed()
        readChanges()
    }

    func readChanges() {
        guard let ref = changesRef, let scope = changes?.scope, !lapsed else { return }
        changesNumber += 1
        let number = changesNumber
        let client = client
        Task { [weak self] in
            let found = await self?.attempt { () -> AgentChanges in
                let record: AgentChangesRecord
                switch scope {
                case .session: record = try await client.agentChanges(ref, scope: "session")
                case .uncommitted: record = try await client.agentChanges(ref, scope: "uncommitted")
                case .turn(let message): record = try await client.turnChanges(ref, scope: "turn", message: message)
                }
                // A diff of large files takes a while.
                return await Task.detached { AgentsSpace.changes(record, scope: scope) }.value
            }
            guard let self, let found, number == changesNumber else { return }
            switch found {
            case .success(let found): changes = found
            case .failure: changes?.phase = .failed
            }
            changed()
        }
    }

    nonisolated static func changes(_ record: AgentChangesRecord, scope: AgentChanges.Scope) -> AgentChanges {
        var out = AgentChanges()
        out.scope = scope
        out.phase = .ready
        out.truncated = record.truncated == true
        out.wider = scope != .uncommitted
            && (record.scope == "workspace" || record.source == "uncommitted" || record.computerOutdated == true)
        out.files = record.files.map { file in
            let kind: AgentFileChange.Kind = switch file.status {
            case "added": .added
            case "deleted": .deleted
            case "modified": .modified
            default: file.oldText.isEmpty && !file.newText.isEmpty ? .added
                : file.newText.isEmpty && !file.oldText.isEmpty ? .deleted : .modified
            }
            var change = AgentFileChange(path: file.path, kind: kind)
            if file.redacted == true { change.hidden = .protected }
            else if file.binary == true { change.hidden = .binary }
            else if file.large == true { change.hidden = .large }
            else {
                (change.hunks, change.added, change.removed) = LineDiff.hunks(old: file.oldText, new: file.newText)
                change.oldText = file.oldText
                change.newText = file.newText
            }
            return change
        }
        return out
    }

    // MARK: A new session

    func beginStart(computer: String?, folder: String?) {
        guard !closed, !lapsed else { return }
        sheetNumber += 1
        var start = AgentStart()
        // Without a place asked for, where the last session was started, while that is still there.
        let last = engine.env.preferences.string(lastStartKey)?.split(separator: "\n").map(String.init) ?? []
        let online = machines.filter { Self.status($0) == .online }.map(\.id)
        start.computer = computer ?? last.first.flatMap { online.contains($0) ? $0 : nil } ?? online.first
        let folders = start.computer.flatMap { trees[$0]?.folders } ?? []
        start.folder = folder ?? (last.count == 2 && last[0] == start.computer
            ? folders.first { $0.id == last[1] }?.id : nil) ?? folders.first?.id
        draft = start
        startDefaults = nil
        startChosePermissions = false
        loadStart()
    }

    /// Per user: where the last new session was.
    private var lastStartKey: String { "agents.lastStart." + key }

    func cancelStart() {
        sheetNumber += 1
        startNumber += 1
        draft = nil
        changed()
    }

    func updateStart(_ change: (inout AgentStart) -> Void) {
        guard let before = draft, !before.starting else { return }
        var next = before
        change(&next)
        if next.permissions != before.permissions { startChosePermissions = true }
        next.title = String(next.title.prefix(120))
        // The mode follows the permissions while it is the one they came with.
        if next.permissions != before.permissions, next.mode == before.mode,
           before.mode == Self.mode(for: before.permissions, of: before.modes) {
            next.mode = Self.mode(for: next.permissions, of: next.modes)
        }
        if next.computer != before.computer {
            if next.folder == before.folder { next.folder = next.computer.flatMap { trees[$0]?.folders.first?.id } }
            next.engines = []; next.engine = nil
        }
        let reload = next.computer != before.computer || next.folder != before.folder || next.engine != before.engine
        if reload {
            next.models = []; next.model = nil; next.modes = []; next.mode = nil
            next.problem = nil; next.defaultModelMissing = false
        }
        draft = next
        if reload { loadStart() } else { changed() }
    }

    /// As the web: `plan` for Plan and `build` otherwise, when there are such.
    nonisolated static func mode(for permissions: AgentPermissions, of modes: [AgentChoice]) -> String? {
        let wanted = permissions == .plan ? "plan" : "build"
        return modes.first { $0.id == wanted }?.id ?? modes.first?.id
    }

    /// The permission step as the server stores it.
    static func permissions(step: String?) -> AgentPermissions? {
        switch step {
        case "deny": .plan
        case "ask": .ask
        case "auto": .auto
        case "allow": .allow
        default: nil
        }
    }

    /// The user's defaults for new sessions, best effort: without them it starts in Ask.
    private func readStartDefaults(_ sheet: Int) async {
        guard startDefaults == nil else { return }
        let client = client
        let found = await attempt { try await client.autoApproval() }
        guard sheet == sheetNumber, let found else { return }
        var defaults: (step: AgentPermissions?, model: String?) = (nil, nil)
        if case .success(let approval) = found {
            defaults = (Self.permissions(step: approval.settings.sessionStartStep),
                        approval.settings.sessionStartModel.flatMap { $0.isEmpty ? nil : $0 })
        }
        startDefaults = defaults
        if !startChosePermissions, let step = defaults.step { draft?.permissions = step }
    }

    /// The model the user's default names, as the web finds it. A computer lists the platform's own
    /// models under `pystino/`.
    static func offered(_ models: [AgentEngineModel], _ saved: String) -> AgentEngineModel? {
        models.first { $0.id == saved } ?? models.first { $0.id == "pystino/" + saved }
    }

    /// The engines of the computer, and the models and modes of the one chosen, in the folder.
    func loadStart() {
        startNumber += 1
        let number = startNumber
        guard let computer = draft?.computer else {
            draft?.loading = false
            return changed()
        }
        draft?.loading = true
        changed()
        let client = client, folder = draft?.folder, wanted = draft?.engine
        let sheet = sheetNumber
        Task { [weak self] in
            await self?.readStartDefaults(sheet)
            guard let self, number == startNumber else { return }
            let engines = await self.attempt { try await client.agentEngines(computer: computer) }
            guard let engines, number == startNumber else { return }
            guard case .success(let engines) = engines else {
                if case .failure(let error) = engines { draft?.problem = Self.sendProblem(error) }
                draft?.loading = false
                return changed()
            }
            draft?.engines = engines.map { AgentChoice(id: $0.id, name: $0.id, detail: $0.version ?? "") }
            let engine = engines.first { $0.id == wanted }?.id ?? engines.first?.id
            draft?.engine = engine
            guard let engine else {
                draft?.loading = false
                return changed()
            }
            let found = await attempt {
                async let models = client.agentModels(computer: computer, engine: engine, workspace: folder)
                async let modes = client.agentModes(computer: computer, engine: engine, workspace: folder)
                return (try await models, try await modes)
            }
            guard let found, number == startNumber else { return }
            switch found {
            case .success(let (models, modes)):
                draft?.models = models.map { AgentChoice(id: $0.id, name: $0.label, efforts: $0.efforts) }
                let preferred = startDefaults?.model.flatMap { Self.offered(models, $0) }
                draft?.model = preferred?.id ?? models.first { $0.isDefault == true }?.id ?? models.first?.id
                draft?.defaultModelMissing = preferred == nil && startDefaults?.model != nil && !models.isEmpty
                draft?.modes = modes.map { AgentChoice(id: $0.id, name: $0.label, detail: $0.description ?? "") }
                if let found = draft { draft?.mode = Self.mode(for: found.permissions, of: found.modes) }
            case .failure(let error): draft?.problem = Self.sendProblem(error)
            }
            draft?.loading = false
            changed()
        }
    }

    func startSession(_ text: String) {
        guard !lapsed, let start = draft, !start.starting, !start.loading, let computer = start.computer,
              let folder = start.folder, let engineID = start.engine else { return }
        draft?.starting = true
        draft?.problem = nil
        changed()
        let sheet = sheetNumber
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first
        let given = start.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = given.isEmpty ? line.map { String($0.prefix(60)) } : String(given.prefix(120))
        let client = client
        Task { [weak self] in
            guard let self else { return }
            let list: () async -> [AgentRecord]? = { [weak self] in
                let found = await self?.attempt { try await client.agents(computer: computer, workspace: folder) }
                if case .success(let page)? = found { return page.items }
                return nil
            }
            func matching(_ found: [AgentRecord], _ asked: UnsureStart) -> AgentRecord? {
                found.first { record in
                    !asked.before.contains(record.id) && record.parentId == nil && record.workspaceId == asked.folder
                        && record.engineId == asked.engine && (asked.title == nil || record.title == asked.title)
                }
            }
            var made: AgentRecord?
            var problem: (any Error)?
            var asked: UnsureStart
            if let earlier = unsureStart, earlier.computer == computer, earlier.folder == folder, earlier.engine == engineID {
                // Asked before and not answered: look for it first.
                guard let found = await list() else { return failStart(sheet, .offline) }
                made = matching(found, earlier)
                asked = earlier
                asked.title = title
                asked.before.formUnion(found.map(\.id))
            } else {
                let before: [AgentRecord]
                if let tree = trees[computer], tree.loaded { before = Array(tree.agents.values) }
                else if let found = await list() { before = found }
                else { return failStart(sheet, .offline) }
                asked = UnsureStart(computer: computer, folder: folder, engine: engineID, title: title,
                                    before: Set(before.map(\.id)))
            }
            // Closed or given up before anything was asked of the computer.
            guard !closed, sheet == sheetNumber else { return }
            if made == nil {
                let answer = await attempt {
                    try await client.startAgent(computer: computer, workspace: folder, engine: engineID,
                                                mode: start.mode, model: start.model, title: title)
                }
                switch answer {
                case .success(let record): made = record
                case .failure(let error):
                    problem = error
                    if Self.unsure(error) {
                        unsureStart = asked
                        if let found = await list() { made = matching(found, asked) }
                    }
                case nil: return
                }
            }
            guard !closed else { return }
            guard let made else {
                return failStart(sheet, problem.map(Self.sendProblem) ?? .other)
            }
            unsureStart = nil
            engine.env.preferences.set(computer + "\n" + folder, forKey: lastStartKey)
            if trees[computer]?.agents[made.id] == nil { trees[computer]?.agents[made.id] = made }
            refreshTree(computer)
            // Given up meanwhile: it is in the list, and nothing else is done with it.
            guard sheet == sheetNumber else { return changed() }
            draft = nil
            let ref = AgentRef(computer: computer, agent: made.id)
            open(ref, in: .window)
            views[ref]?.record = made
            // Making one takes no permissions: they are set before the first prompt runs with them.
            // A computer that names none may not hold the session to what was chosen.
            let chosen = start.permissions
            let needs = made.permissions?.known != Self.wire(chosen)
                && (made.permissions != nil || chosen == .plan || chosen == .ask) ? chosen : nil
            if !text.allSatisfy(\.isWhitespace), let view = views[ref] {
                var pending = AgentPendingSend(id: UUID().uuidString.lowercased(), text: text, files: [], uploads: [])
                pending.needs = needs
                view.pending.append(pending)
                deliver(pending.id, in: view)
            } else if let needs {
                setPermissions(needs, of: ref)
            }
            changed()
        }
    }

    private func failStart(_ sheet: Int, _ problem: LiveProblem) {
        guard sheet == sheetNumber else { return }
        draft?.starting = false
        draft?.problem = problem
        changed()
    }
}
#endif
