#if os(macOS) || os(Linux)
import Foundation

/// The session's actions that are one call each, and what a computer and its engine can do.
extension AgentsSpace {
    static func abilities(_ machine: AgentMachine) -> ComputerAbilities {
        var out = ComputerAbilities()
        out.neverReview = machine.agents?.neverReview == true
        guard let detail = machine.agents?.detail else { return out }
        out.roots = detail.web?.workspaceRoots ?? []
        // What a computer does not name, it can't do.
        func has(_ name: String) -> Bool { detail.capabilities?[name]?.bool == true }
        out.files = has("files"); out.write = has("fileWrite"); out.search = has("fileSearch")
        out.upload = has("fileUpload"); out.download = has("fileDownload")
        out.folderDownload = has("folderDownload"); out.delete = has("fileDelete")
        out.git = has("git"); out.terminal = has("terminal")
        out.delegateProfiles = has("delegateProfiles")
        out.agentTools = detail.policy?["agentTools"]?.string != "denied"
        if let policy = detail.policy {
            if policy["files"]?.string == "off" { out.files = false; out.search = false; out.upload = false; out.download = false }
            if policy["fileWrite"]?.string == "denied" { out.write = false; out.upload = false; out.delete = false }
            if policy["terminal"]?.string == "denied" { out.terminal = false }
        }
        return out
    }

    func abilities(_ computer: String, engine: String?) -> SessionAbilities {
        let engines = machines.first { $0.id == computer }?.agents?.detail?.engines ?? []
        guard let can = (engines.first { $0.id == engine } ?? engines.first)?.capabilities else { return SessionAbilities() }
        func has(_ name: String) -> Bool { can[name]?.bool == true }
        return SessionAbilities(compact: has("compact"), undo: has("revert"), restoresFiles: has("revertFiles"),
                                redo: has("revert") && can["unrevert"]?.bool != false, fork: has("fork"))
    }

    func readModes(_ view: SessionView, _ record: AgentRecord) {
        let client = client, computer = view.ref.computer
        Task { [weak self, weak view] in
            let found = await self?.attempt {
                try await client.agentModes(computer: computer, engine: record.engineId, workspace: record.workspaceId)
            }
            guard let self, let view else { return }
            // The permissions switch between them: read again with the next detail.
            guard case .success(let modes)? = found else { view.modelsOf = nil; return }
            view.modes = modes
            changed()
        }
    }

    func setMode(_ id: String, of ref: AgentRef) {
        change(ref, "mode", .string(id), what: .setting, { $0.modeId = id }, undo: { $0.modeId = $1.modeId })
    }

    /// Ends the turn that runs, and only then sends: a stop that was refused sends nothing.
    func stopAndSend(_ text: String, to ref: AgentRef) -> Bool {
        guard !closed, !lapsed, let view = views[ref], !view.gone, view.parent == nil,
              view.attachments.allSatisfy({ $0.ready && $0.failed == nil }),
              !text.allSatisfy(\.isWhitespace) else { return false }
        let client = client
        // Held until it goes: a sign-in or an app that ends meanwhile hands it back.
        let id = UUID(), unsent = UnsentText(chatID: ref.draftKey, text: text)
        retrying[id] = unsent
        Task { [weak self] in
            guard let self else { return }
            guard let stopped = await attempt({ try await client.stopAgent(ref) }),
                  retrying.removeValue(forKey: id) != nil else { return }
            switch stopped {
            case .success: if !send(text, to: ref) { engine.env.returnUnsent([unsent]) }
            case .failure(let error):
                // The words go back to the message box they came from.
                engine.env.returnUnsent([unsent])
                show(.stop, error: error)
            }
        }
        return true
    }

    func compact(_ ref: AgentRef) {
        guard !lapsed else { return }
        let client = client
        Task { [weak self] in
            guard let self, case .failure(let error)? = await attempt({ try await client.compactAgent(ref) }) else { return }
            show(.compact, error: error)
        }
    }

    /// Takes a turn back and sends its words again, alone: the files in the message box are for the
    /// next message.
    func tryAgain(_ message: String, text: String, of ref: AgentRef) {
        // Nothing is taken back when the words could not go again.
        // One at a time: a second click would take back one turn more.
        guard !retrying.values.contains(where: { $0.chatID == ref.draftKey }) else { return }
        guard writable(ref) != nil, !text.allSatisfy(\.isWhitespace) else { return show(.send, .other) }
        // Held until it goes: a sign-in that ends meanwhile hands it back.
        let id = UUID(), unsent = UnsentText(chatID: ref.draftKey, text: text)
        retrying[id] = unsent
        takeBack(message, of: ref) { [weak self] taken in
            // Nil: it was handed back with the rest, or the account is gone.
            guard let self, retrying.removeValue(forKey: id) != nil else { return }
            switch taken {
            case .success:
                if !send(text, to: ref, attaching: false) {
                    engine.env.returnUnsent([unsent])
                    show(.send, .other)
                }
            // The turn may be gone all the same.
            case .failure(let error): if Self.unsure(error) { engine.env.returnUnsent([unsent]) }
            }
        }
    }

    func undo(_ message: String?, of ref: AgentRef) {
        takeBack(message, of: ref, then: { _ in })
    }

    /// `then` runs once the history was read anew, with how the taking back went.
    private func takeBack(_ message: String?, of ref: AgentRef,
                          then: @escaping @MainActor (Result<Void, any Error>) -> Void) {
        guard !lapsed, let view = views[ref] else { return }
        let client = client
        Task { [weak self, weak view] in
            guard let self, let view else { return }
            let done = await attempt { try await client.revertAgent(ref, message: message) }
            let taken: Result<Void, any Error>
            switch done {
            case .success:
                view.undone = message != nil
                taken = .success(())
            case .failure(let error):
                show(.undo, error: error)
                taken = .failure(error)
            case nil: return
            }
            // The history is another one now: it is read anew. A refused revert may also have
            // changed it, where not every file could be put back.
            view.stopFollowing()
            view.fold = TimelineFold()
            follow(view)
            if ref == changesRef { readChanges() }
            changed()
            then(taken)
        }
    }

    func loadCommands(_ ref: AgentRef) {
        guard !lapsed, let view = views[ref], view.commands == nil, !view.readingCommands else { return }
        view.readingCommands = true
        let client = client
        Task { [weak self, weak view] in
            let found = await self?.attempt { try await client.agentCommands(ref) }
            guard let self, let view else { return }
            view.readingCommands = false
            switch found {
            case .success(let commands): view.commands = commands
            case .failure(let error):
                if (error as? APIError)?.code.known == .not_supported_by_computer { view.commands = [] }
            case nil: return
            }
            changed()
        }
    }
}
#endif
