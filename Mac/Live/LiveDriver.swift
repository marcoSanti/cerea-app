import AppKit
import CereaCore

/// Joins the screens to `ChatEngine`: actions go in, `LiveState` comes out and is copied into the
/// store. Nothing here decides anything the engine can decide.
@MainActor
final class LiveDriver {
    let engine: ChatEngine
    private let store: MacStore
    private let system: LiveSystem
    /// This computer's connection.
    private var computer: (any ComputerHost)?
    private var files: [String: LiveFile] = [:]
    private var agentFiles: [String: LiveFile] = [:]
    private var agentsDrawn = ContinuousClock.now
    private var agentsDue = false
    private var agentAsks: Set<String> = []
    private var restored = false
    private var applying = false
    /// When the screens were last redrawn, and whether a redraw is waiting.
    private var drawn = ContinuousClock.now
    private var due = false
    /// Edits are being saved, or the user is asked about them, before something that would lose them.
    private var settling = false
    /// What has been said aloud: the chat that was replying, and the asks announced.
    private var replying: String??
    private var announced: Set<String> = []

    init(store: MacStore, system: LiveSystem) {
        self.store = store
        self.system = system
        var environment = LiveEnvironment(directory: system.directory, downloads: system.downloads,
                                          deviceName: Host.current().localizedName ?? "Mac",
                                          preferences: system.preferences) { system.openBrowser($0) }
        environment.notify = { system.post($0) }
        environment.diagnose = { await LiveSystem.diagnose($0) }
        environment.pasted = system.pasted
        environment.quarantine = { try LiveSystem.quarantine($0) }
        environment.deviceLocation = { await LocationReader.shared.read() }
        environment.forgetLocation = { LocationReader.shared.forget() }
        environment.forgetAccount = { system.forgetNotifications() }
        environment.returnUnsent = { texts in
            for unsent in texts { store.drafts.giveBack(unsent.text, to: unsent.chatID) }
        }
        environment.takenBack = { unsent in
            store.drafts.putBack(unsent.text, to: unsent.chatID, after: unsent.after)
            LiveDriver.say(L("Put back into the message box"))
        }
        environment.keepUnsent = { store.drafts.kept = $0.isEmpty ? nil : $0 }
        store.apps.announce = { LiveDriver.say(L("Something waits for your approval")) }
        environment.savedUnsent = { store.drafts.saved(for: $0) }
        environment.chatLost = { store.drafts.abandon($0) }
        environment.chatMade = { was, id in
            store.drafts.moved(was, to: id)
            store.renamedChats[id] = store.renamedChats[was] ?? was
            store.visits.rename(.chat(was), to: .chat(id))
        }
        engine = ChatEngine(environment: environment)

        store.sidebar = SidebarState(phase: .loading)
        store.transcript = TranscriptState()
        store.composer = ComposerState()
        clearAgents()
        store.account = AccountState(name: "", server: "")
        store.notifications = system.notificationSettings
        store.starters = liveStarters()
        connect()
        MacDelegate.unsavedEdits = { [weak store] in store?.mayHaveUnsavedEdits == true }
        MacDelegate.settleEdits = { [weak store] in await store?.settleEdits(goOn: L("Quit Anyway")) ?? true }
        startComputer()
        startAgents()
        store.restore()
        system.start(engine: engine, store: store, computer: computer)
        engine.onChange = { [weak self] in self?.changed() }
        // What is on its way or did not get through is kept for the next launch.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [engine] _ in
            MainActor.assumeIsolated {
                store.drafts.leave(engine.unsentTexts())
            }
        }
        apply()
        engine.start()
    }

    /// galopin and Node are put into the app when it is packaged (docs/packaging.md); without them
    /// the screen says that this copy can't connect the Mac.
    private func startComputer() {
        let store = store, system = system, engine = engine
        let galopin = Bundle.main.bundlePath + "/Contents/Helpers/galopin"
        let node = (Bundle.main.resourcePath ?? "") + "/node"
        let files = FileManager.default
        var environment = ComputerEnvironment(
            bundledGalopin: files.isExecutableFile(atPath: galopin) ? galopin : nil,
            bundledNode: files.fileExists(atPath: node) ? node : nil,
            supportDirectory: system.directory + "/computer",
            homeDirectory: NSHomeDirectory(),
            processEnvironment: ProcessInfo.processInfo.environment,
            isMac: true,
            openBrowser: { system.openBrowser($0) })
        ComputerHosting.add(to: &environment)
        let made = ComputerEngine(environment: environment)
        made.onChange = { [weak made] in
            guard let state = made?.state, store.computer != state else { return }
            store.computer = state
        }
        computer = made
        store.computer = made.state
        store.computerActions = made
        store.signInForComputer = { engine.signInForComputer() }
        MacDelegate.shutdown = { await made.shutdownInBackground() }
        engine.computer = made
    }

    /// The coding agents on the user's computers, followed with the same sign-in.
    private func startAgents() {
        let system = system, engine = engine
        var environment = AgentsEnvironment(notify: { system.post(engine.marked($0)) })
        environment.preferences = system.preferences
        let store = store
        environment.returnUnsent = { texts in
            for unsent in texts { store.drafts.giveBack(unsent.text, to: unsent.chatID) }
        }
        let made = AgentsEngine(environment: environment)
        made.onChange = { [weak self] in self?.agentsChanged() }
        store.agentsActions = made
        store.actions.signInAgain = { engine.signInForAgents() }
        engine.agents = made
        showAgents(made.state)
    }

    /// As `changed()`: a session that works grows many times a second.
    private func agentsChanged() {
        guard !agentsDue, let agents = engine.agents else { return }
        // Made anew at each reading: once is enough.
        let state = agents.state
        let wait = Duration.milliseconds(80) - (ContinuousClock.now - agentsDrawn)
        // What the user has just opened or closed shows at once.
        let sameScreen = store.openHead?.ref == state.open?.ref && store.besideHead?.ref == state.beside?.ref
        guard sameScreen, wait > .zero else { return showAgents(state) }
        agentsDue = true
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self else { return }
            agentsDue = false
            if let agents = self.engine.agents { showAgents(agents.state) }
        }
    }

    /// A reply grows many times a second: the screens follow it at most every 80 ms. Another chat
    /// than the one drawn shows at once, also while a redraw is waiting.
    private func changed() {
        let wait = Duration.milliseconds(80) - (ContinuousClock.now - drawn)
        let mayWait = ChatOpening.redrawMayWait(streaming: store.composer.streaming, open: engine.openChatID,
                                                drawn: store.transcript.chat)
        guard mayWait, wait > .zero else { return apply() }
        guard !due else { return }
        due = true
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.due = false
            self?.apply()
        }
    }

    private func reveal(_ message: String, in chat: String) {
        // The search for the message waits for the question about a changed file.
        if chat != store.selection,
           !store.mayLeaveFile({ [weak self] in self?.reveal(message, in: chat) }) { return }
        store.select(chat)
        Task { @MainActor [weak self, engine] in
            if await engine.reveal(message, in: chat), self?.store.selection == chat { self?.store.scrollTarget = message }
        }
    }

    private func connect() {
        var actions = MacActions()
        let engine = engine
        actions.submitServer = { engine.submitServer($0) }
        actions.cancelSetup = { engine.cancelSetup() }
        actions.reopenSignIn = { engine.reopenSignIn() }
        actions.cancelSignIn = { engine.cancelSignIn() }
        // Both can still be given up, so nothing is thrown away yet: another account's sign-in does that.
        actions.switchAccount = { [weak self] in
            self?.afterEdits(L("Switch Account"), keeping: true) { engine.switchAccount() }
        }
        actions.trustCertificate = { engine.trustCertificate() }
        actions.changeServer = { [weak self] in
            self?.afterEdits(L("Change Server"), keeping: true) { engine.changeServer() }
        }
        actions.signOut = { [weak self] in
            self?.afterEdits(L("Sign Out")) {
                self?.forget()
                engine.signOut()
            }
        }
        actions.open = { [weak self] id in
            guard let self, !applying else { return }
            engine.open(id)
            // At once, so no frame shows the chat before this one.
            apply()
        }
        actions.rename = { engine.rename($0, $1) }
        actions.move = { engine.move($0, to: $1) }
        actions.delete = { [weak self] id, sessions in
            // Its draft goes with it, not before: a delete that fails gives the chat back.
            engine.delete(id, sessions: sessions) {
                self?.store.drafts.remove(id)
                self?.store.visits.forget(.chat(id))
            }
        }
        actions.reload = { engine.reload() }
        actions.loadMoreChats = { engine.loadMoreChats() }
        actions.regenerateTitle = { engine.regenerateTitle($0) }
        actions.reveal = { [weak self] chat, message in self?.reveal(message, in: chat) }
        actions.chatDeleted = { engine.isDeleted($0) }
        actions.act = { [weak self] action, ids, sessions, done in
            Task { @MainActor in
                let failed = await engine.act(action, on: ids, sessions: sessions)
                if action == .delete { for id in ids where !failed.contains(id) {
                    self?.store.drafts.remove(id)
                    self?.store.visits.forget(.chat(id))
                } }
                done(failed)
            }
        }
        actions.search = { engine.search($0) }
        actions.dismissNotice = { engine.dismissNotice() }
        actions.send = { [weak self] text in
            let taken = engine.send(text)
            self?.apply()
            return taken
        }
        actions.stop = { engine.stop() }
        actions.sendBare = { [weak self] text in
            let taken = engine.sendBare(text)
            self?.apply()
            return taken
        }
        actions.stopAndSend = { [weak self] text in
            let taken = engine.stopAndSend(text)
            self?.apply()
            return taken
        }
        actions.editWaiting = { engine.editWaiting($0) }
        actions.cancelWaiting = { engine.cancelWaiting($0) }
        actions.retry = { engine.retry($0) }
        actions.edit = { engine.edit($0, $1) }
        actions.showBranch = { engine.showBranch($0, $1) }
        actions.answer = { [weak self] id, action, values in
            engine.answer(id, action: action, values: values)
            // At once: the buttons lock.
            self?.apply()
        }
        actions.selectModel = { engine.selectModel($0) }
        actions.revealRail = { [weak self] id in
            let found = engine.revealRail(id)
            self?.apply()
            return found
        }
        actions.railAnswer = { engine.railAnswer($0) }
        actions.selectLinkedModel = { [weak self] id in
            let taken = engine.selectModel(fromLink: id)
            self?.apply()
            return taken
        }
        actions.showLinkedBranch = { [weak self] message, chat in
            Task { @MainActor in
                if await engine.reveal(message, in: chat) == false, self?.store.selection == chat {
                    self?.store.hint = L("The app can't open this link.")
                }
            }
        }
        actions.selectEffort = { engine.selectEffort($0) }
        actions.toggleConnector = { engine.toggleConnector($0) }
        actions.loadEarlier = { [weak self] in engine.loadEarlier(); self?.apply() }
        actions.attach = { [system] in engine.attach(system.typed($0)) }
        actions.attachData = { [system] data, name in
            if let url = system.temporaryFile(data, name: name) { engine.attach(system.typed([url]), temporary: true) }
        }
        actions.removeAttachment = { engine.removeAttachment($0) }
        actions.openLink = { [system] in system.openLink($0) }
        store.chatActions = ChatWiring.actions(engine)
        actions.attachToSession = { [weak self] urls, ref in
            self?.store.agentsActions?.attach(urls, temporary: false, to: ref)
        }
        actions.attachDataToSession = { [weak self, system] data, name, ref in
            if let url = system.temporaryFile(data, name: name) {
                self?.store.agentsActions?.attach([url], temporary: true, to: ref)
            }
        }
        actions.openAgentsOnTheWeb = { [weak self, system] in
            guard let self else { return }
            let server = store.account.server
            if let url = URL(string: (server.contains("://") ? server : "https://" + server) + "/code") { system.openLink(url) }
        }
        actions.openSystemNotifications = { [system] in system.openSystemNotifications() }
        actions.testNotification = { [system] in system.test() }
        actions.readLoginItem = { [weak self] in
            guard let self else { return }
            let now = LoginItem.state
            // A refusal stays on screen until macOS says something else.
            if store.loginItem != now {
                store.loginItem = now
                store.loginItemRefused = false
            }
        }
        actions.setStartAtLogin = { [weak self] on in
            let result = LoginItem.set(on)
            self?.store.loginItem = result.state
            self?.store.loginItemRefused = result.refused
        }
        actions.openLoginItems = { LoginItem.openSystemSettings() }
        actions.openFile = { [weak self] id in
            guard let self, let file = files[id] ?? agentFiles[id] else { return }
            store.openFile(file)
        }
        actions.saveFile = { [weak self] id in
            guard let self, let file = files[id] ?? agentFiles[id] else { return }
            store.actions.saveLive(file)
        }
        actions.saveLive = { [weak self] file in
            guard let self else { return }
            system.chooseSave(ChatEngine.fileName(file.name)) { [weak self] url in
                Task { _ = await self?.engine.save(file, to: url) }
            }
        }
        actions.saveData = { [weak self] name, data in
            guard let self else { return }
            system.chooseSave(ChatEngine.fileName(name)) { [weak self] url in _ = self?.engine.write(data, to: url) }
        }
        actions.fetch = { [weak self] file in await self?.engine.fetch(file) }
        actions.officePreview = { [weak self] in await self?.store.pages?.officePreview($0) }
        actions.copyData = { [weak self] name, data in self?.engine.copy(named: name, of: data) }
        actions.copyFile = { [weak self] name, url in self?.engine.copy(of: url, named: name) }
        actions.reread = { [weak self] in self?.engine.reread() }
        actions.notificationsChanged = { [weak self] in
            guard let self else { return }
            system.save(store.notifications) { blocked in
                if self.store.notifications.blocked != blocked { self.store.notifications.blocked = blocked }
            }
        }
        store.actions = actions
    }

    /// Runs what would lose edits once they are saved, or the user has given them up.
    private func afterEdits(_ goOn: String, keeping: Bool = false, _ then: @escaping @MainActor () -> Void) {
        // Saving or asking already: a second press adds nothing.
        guard !settling else { return }
        guard store.mayHaveUnsavedEdits else { return then() }
        settling = true
        Task { [weak self] in
            let goes = await self?.store.settleEdits(goOn: goOn, keeping: keeping) == true
            self?.settling = false
            if goes { then() }
        }
    }

    /// Signing out: nothing typed stays on this Mac.
    private func forget() {
        store.sharing = nil
        Presentation.end()
        store.discardAllEdits()
        store.drafts = Drafts()
        store.answers = [:]
        store.folds = Folds()
        store.selection = nil
        store.search = ""
        clearAgents()
        store.startText = ""
        agentFiles = [:]
        agentAsks = []
    }

    private func clearAgents() {
        store.panel = nil
        store.agentSession = nil
        store.agentBeside = nil
        store.agentChanges = nil
        store.agents = AgentsViewState()
    }

    /// The one place where agent sessions reach the screens.
    private func showAgents(_ state: AgentsState) {
        agentsDrawn = .now
        var mapping = LiveMapping()
        let (lists, open, beside) = mapping.agents(state)
        agentFiles = mapping.files
        // The sessions first: what follows from one opening reads the sheet as it was.
        if store.agentSession != open { store.agentSession = open }
        if store.agentBeside != beside { store.agentBeside = beside }
        if store.agentChanges != state.changes { store.agentChanges = state.changes }
        if store.agents != lists { store.agents = lists }
        let hasSessions = state.phase != .hidden
        if store.notifications.hasSessions != hasSessions { store.notifications.hasSessions = hasSessions }
        let asks = [open, beside].compactMap { $0 }
            .flatMap { $0.transcript.messages.flatMap { $0.blocks.compactMap(\.openAsk) } }
        if asks.contains(where: { agentAsks.insert($0).inserted }) { Self.say(L("Something waits for your approval")) }
    }

    private func apply() {
        applying = true
        defer { applying = false }
        drawn = .now
        #if DEBUG
        OpeningClock.shared.count(.apply)
        #endif
        let state = engine.state

        if !state.accountKey.isEmpty, state.accountKey != store.drafts.account {
            if store.drafts.claim(state.accountKey) {
                store.discardAllEdits()
                store.answers = [:]
                store.folds = Folds()
                store.selection = nil
                store.search = ""
            }
        }

        var mapping = LiveMapping()
        let phase = mapping.phase(state.phase)
        var account = AccountState(name: state.account.name, server: state.account.server, email: state.account.email)
        account.caveat = state.account.caveat
        let connection = mapping.connection(state.connection)
        let sidebar = mapping.sidebar(state.sidebar)
        let transcript = mapping.transcript(state.transcript)
        let composer = mapping.composer(state.composer)
        files = mapping.files
        #if DEBUG
        OpeningClock.shared.built(transcript)
        #endif

        if store.pages !== engine.pages { store.pages = engine.pages }
        // Once it is known whose sign-in this is: another account's edits went above.
        if !state.accountKey.isEmpty, let pages = engine.pages { store.rebindEdits(pages) }
        if store.account != account { store.account = account }
        if store.connection != connection { store.connection = connection }
        if store.sidebar != sidebar { store.sidebar = sidebar }

        if state.accountKey.isEmpty {
            restored = false
        } else if !restored {
            restored = true
            // The chat shown last time: its kept copy shows at once.
            if let last = store.selection {
                engine.open(last)
                return apply()
            }
        } else if state.openID != store.selection {
            follow(state.openID)
        }
        if store.transcript != transcript {
            store.transcript = transcript
            #if DEBUG
            OpeningClock.shared.stored(transcript)
            #endif
        }
        if store.composer != composer { store.composer = composer }
        if store.phase != phase { store.phase = phase }
        let notice = state.notice.map { NoticeState(id: $0.id, text: LiveMapping.words($0)) }
        if store.notice != notice { store.notice = notice }
        announce(transcript)
    }

    /// VoiceOver hears that a reply is finished and that something waits.
    private func announce(_ transcript: TranscriptState) {
        guard transcript.chat == store.selection else { return }
        let streaming = store.composer.streaming
        if !streaming, replying == .some(store.selection) { Self.say(L("Reply finished")) }
        replying = streaming ? .some(store.selection) : nil
        let asks = transcript.messages.flatMap { $0.blocks.compactMap(\.openAsk) }
        if asks.contains(where: { announced.insert($0).inserted }) { Self.say(L("Something waits for your approval")) }
    }

    static func say(_ words: String) {
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The engine changed which chat is shown: a new chat got its id, or the open one is gone.
    private func follow(_ id: String?) {
        store.selection = id
    }

    private func liveStarters() -> [StarterState] {
        [StarterState(id: "doc", title: L("Draft a document"), symbol: "doc.text", prompt: L("Draft a short document about ")),
         StarterState(id: "file", title: L("Analyse a file"), symbol: "doc.text.magnifyingglass", prompt: L("Analyse the attached file and ")),
         StarterState(id: "plan", title: L("Plan something"), symbol: "checklist", prompt: L("Help me plan ")),
         StarterState(id: "about", title: L("Ask about Cerea"), symbol: "sparkles",
                      prompt: L("What can you do in Cerea, and what should I try first?"), send: true)]
    }
}
