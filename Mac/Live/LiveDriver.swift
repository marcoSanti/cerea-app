import AppKit
import CereaCore

/// Joins the screens to `ChatEngine`: actions go in, `LiveState` comes out and is copied into the
/// store. Nothing here decides anything the engine can decide.
@MainActor
final class LiveDriver {
    let engine: ChatEngine
    private let store: MacStore
    private let system: LiveSystem
    private var files: [String: LiveFile] = [:]
    private var restored = false
    private var applying = false
    /// When the screens were last redrawn, and whether a redraw is waiting.
    private var drawn = ContinuousClock.now
    private var due = false
    /// What has been said aloud: the chat that was replying, and the asks announced.
    private var replying: String??
    private var announced: Set<String> = []

    init(store: MacStore, system: LiveSystem) {
        self.store = store
        self.system = system
        var environment = LiveEnvironment(directory: system.directory, downloads: system.downloads,
                                          deviceName: Host.current().localizedName ?? "Mac",
                                          preferences: system.preferences) { system.openBrowser($0) }
        environment.keychainService = system.keychainService
        environment.notify = { system.post($0) }
        environment.diagnose = { await LiveSystem.diagnose($0) }
        environment.pasted = system.pasted
        environment.quarantine = { try LiveSystem.quarantine($0) }
        environment.forgetAccount = { system.forgetNotifications() }
        environment.returnUnsent = { texts in
            for unsent in texts { store.drafts.giveBack(unsent.text, to: unsent.chatID) }
        }
        environment.chatMade = { was, id in
            store.drafts.moved(was, to: id)
            store.renamedChats[id] = store.renamedChats[was] ?? was
        }
        engine = ChatEngine(environment: environment)

        store.sidebar = SidebarState(phase: .loading)
        store.transcript = TranscriptState()
        store.composer = ComposerState()
        store.account = AccountState(name: "", server: "")
        store.notifications = system.notificationSettings
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        store.about.version = version ?? store.about.version
        store.starters = liveStarters()
        connect()
        store.restore()
        system.start(engine: engine, store: store)
        engine.onChange = { [weak self] in self?.changed() }
        // What is on its way or did not get through is kept for the next launch.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [engine] _ in
            MainActor.assumeIsolated {
                for unsent in engine.unsentTexts() { store.drafts.giveBack(unsent.text, to: unsent.chatID) }
            }
        }
        apply()
        engine.start()
    }

    /// A reply grows many times a second: the screens follow it at most every 80 ms.
    private func changed() {
        guard !due else { return }
        let wait = Duration.milliseconds(80) - (ContinuousClock.now - drawn)
        guard store.composer.streaming, wait > .zero else { return apply() }
        due = true
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.due = false
            self?.apply()
        }
    }

    private func connect() {
        var actions = MacActions()
        let engine = engine
        actions.submitServer = { engine.submitServer($0) }
        actions.cancelSetup = { engine.cancelSetup() }
        actions.reopenSignIn = { engine.reopenSignIn() }
        actions.cancelSignIn = { engine.cancelSignIn() }
        actions.switchAccount = { engine.switchAccount() }
        actions.trustCertificate = { engine.trustCertificate() }
        actions.changeServer = { engine.changeServer() }
        actions.signOut = { [weak self] in
            self?.forget()
            engine.signOut()
        }
        actions.open = { [weak self] id in
            guard let self, !applying else { return }
            engine.open(id)
            // At once, so no frame shows the chat before this one.
            apply()
        }
        actions.rename = { engine.rename($0, $1) }
        actions.move = { engine.move($0, to: $1) }
        actions.delete = { [weak self] id in
            self?.store.drafts.remove(id)
            engine.delete(id)
        }
        actions.reload = { engine.reload() }
        actions.loadMoreChats = { engine.loadMoreChats() }
        actions.search = { engine.search($0) }
        actions.dismissNotice = { engine.dismissNotice() }
        actions.send = { [weak self] text in
            let taken = engine.send(text)
            self?.apply()
            return taken
        }
        actions.stop = { engine.stop() }
        actions.retry = { engine.retry($0) }
        actions.edit = { engine.edit($0, $1) }
        actions.showBranch = { engine.showBranch($0, $1) }
        actions.answer = { [weak self] id, action, values in
            engine.answer(id, action: action, values: values)
            // At once: the buttons lock.
            self?.apply()
        }
        actions.selectModel = { engine.selectModel($0) }
        actions.selectEffort = { engine.selectEffort($0) }
        actions.toggleConnector = { engine.toggleConnector($0) }
        actions.loadEarlier = { [weak self] in engine.loadEarlier(); self?.apply() }
        actions.attach = { [system] in engine.attach(system.typed($0)) }
        actions.attachData = { [system] data, name in
            if let url = system.temporaryFile(data, name: name) { engine.attach(system.typed([url]), temporary: true) }
        }
        actions.removeAttachment = { engine.removeAttachment($0) }
        actions.openLink = { [system] in system.openLink($0) }
        actions.openSystemNotifications = { [system] in system.openSystemNotifications() }
        actions.openFile = { [weak self] id in
            guard let self, let file = files[id] else { return }
            Task { if let url = await engine.fetch(file) { self.system.open(url) } }
        }
        actions.saveFile = { [weak self] id in
            guard let self, let file = files[id] else { return }
            system.chooseSave(ChatEngine.fileName(file.name)) { url in
                Task { _ = await engine.save(file, to: url) }
            }
        }
        actions.notificationsChanged = { [weak self] in
            guard let self else { return }
            system.save(store.notifications) { blocked in
                if self.store.notifications.blocked != blocked { self.store.notifications.blocked = blocked }
            }
        }
        store.actions = actions
    }

    /// Signing out: nothing typed stays on this Mac.
    private func forget() {
        store.drafts = Drafts()
        store.answers = [:]
        store.folds = Folds()
        store.selection = nil
        store.search = ""
    }

    private func apply() {
        applying = true
        defer { applying = false }
        drawn = .now
        let state = engine.state

        if !state.accountKey.isEmpty, state.accountKey != store.drafts.account {
            if store.drafts.claim(state.accountKey) {
                store.answers = [:]
                store.folds = Folds()
                store.selection = nil
                store.search = ""
            }
        }

        var mapping = LiveMapping()
        let phase = mapping.phase(state.phase)
        let account = AccountState(name: state.account.name, server: state.account.server, email: state.account.email)
        let connection = mapping.connection(state.connection)
        let sidebar = mapping.sidebar(state.sidebar)
        let transcript = mapping.transcript(state.transcript)
        let composer = mapping.composer(state.composer)
        files = mapping.files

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
        if store.transcript != transcript { store.transcript = transcript }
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
        if !streaming, replying == .some(store.selection) { say(L("Reply finished")) }
        replying = streaming ? .some(store.selection) : nil
        let asks = transcript.messages.flatMap { $0.blocks.compactMap(\.openAsk) }
        if asks.contains(where: { announced.insert($0).inserted }) { say(L("Something waits for your approval")) }
    }

    private func say(_ words: String) {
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
         StarterState(id: "plan", title: L("Plan something"), symbol: "checklist", prompt: L("Help me plan "))]
    }
}
