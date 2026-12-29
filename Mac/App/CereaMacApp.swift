import AppKit
import CereaCore
import SwiftUI

@main
struct CereaMacApp: App {
    @NSApplicationDelegateAdaptor(MacDelegate.self) private var delegate
    @State private var store: MacStore
    /// Sample data, only for `--pictures`.
    #if DEBUG
    private let sample: SampleDriver?
    #endif
    private let live: LiveDriver?
    @AppStorage("menuBarIcon", store: AppDefaults.current) private var menuBarIcon = true

    init() {
        let store = MacStore()
        // Test hooks are in debug builds only.
        #if DEBUG
        if PictureRunner.folder != nil {
            let driver = SampleDriver(store: store)
            sample = driver
            live = nil
            PictureRunner.store = store
            PictureRunner.driver = driver
        } else {
            sample = nil
            live = EndToEnd.driver(store: store)
        }
        #else
        live = LiveDriver(store: store, system: LiveSystem())
        #endif
        _store = State(initialValue: store)
        MacDelegate.openLink = { url in
            MacDelegate.showMain()
            store.openLink(url)
        }
        for url in MacDelegate.waitingLinks { store.openLink(url) }
        MacDelegate.waitingLinks = []
        // The first key or click ends the time in which the window's own choice doesn't count.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated { store.keyboard.userActed() }
            return event
        }
    }

    var body: some Scene {
        Window("Cerea", id: MacDelegate.mainWindow) {
            MacRootView(store: store)
                .frame(minWidth: 760, minHeight: 520)
                #if DEBUG
                .background(PictureHooks())
                #endif
                .background(WindowOpener())
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified)
        .commands { MacCommands(store: store) }
        Settings {
            MacSettingsView(store: store)
        }
        MenuBarExtra("Cerea", systemImage: "bubble.left.and.bubble.right", isInserted: $menuBarIcon) {
            StatusMenu(store: store)
        }
    }
}

final class MacDelegate: NSObject, NSApplicationDelegate {
    nonisolated static let mainWindow = "main"
    /// Opens the main window. Set by whatever has SwiftUI's `openWindow`: the menus, which are there
    /// also when no window is, and the window itself.
    @MainActor static var openMain: () -> Void = {}
    /// Takes a `cerea://` link; set once there is a store.
    @MainActor static var openLink: (@MainActor (URL) -> Void)?
    @MainActor static var waitingLinks: [URL] = []
    /// Stops what runs for this computer, before the app quits. Nil: nothing to stop.
    @MainActor static var shutdown: (@MainActor () async -> Void)?
    /// Whether edits are unsaved, and what saves them or asks before they are lost.
    @MainActor static var unsavedEdits: (@MainActor () -> Bool)?
    @MainActor static var settleEdits: (@MainActor () async -> Bool)?
    /// The app was opened at login, and the user has not asked for its window yet.
    @MainActor static var startingHidden = false
    /// The longest a quit waits for `shutdown`.
    private static let patience: TimeInterval = 10
    private var quitting = false
    private var replied = false
    // Closing the window leaves the app in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if PictureRunner.folder != nil { PictureRunner.start() }
        #endif
        Self.keepShortcutsCurrent()
        guard LoginItem.openedTheApp else { return }
        Self.startingHidden = true
        Self.closeMainWindow()
        // SwiftUI may order the window in at any later moment, more than once on a slow login.
        Task { @MainActor in
            let end = Date().addingTimeInterval(10)
            while Self.startingHidden && Date() < end {
                Self.closeMainWindow()
                try? await Task.sleep(for: .milliseconds(100))
            }
            Self.startingHidden = false
        }
    }

    /// SwiftUI brings a menu's items up to date only when the menu opens: until then a command that was
    /// disabled stays so for its shortcut too. So they are brought up to date before a shortcut is looked up.
    @MainActor private static func keepShortcutsCurrent() {
        // For as long as the app runs.
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) {
                MainActor.assumeIsolated {
                    for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
                }
            }
            return event
        }
    }

    /// The user asks for the main window: it opens, and stays open also just after a login.
    @MainActor static func showMain() {
        startingHidden = false
        openMain()
    }

    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == AppLink.scheme {
            if let open = Self.openLink { open(url) } else { Self.waitingLinks.append(url) }
        }
    }

    /// A click on the Dock icon, or the app opened again.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { Self.startingHidden = false } else { Self.showMain() }
        return true
    }

    /// At login only the menu bar item shows: the window is closed as soon as there is one.
    @MainActor static func closeMainWindow() {
        guard startingHidden else { return }
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(mainWindow) == true && window.isVisible {
            window.close()
        }
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        let unsaved = Self.unsavedEdits?() == true
        guard unsaved || Self.shutdown != nil else { return .terminateNow }
        quitting = true
        Task { @MainActor in
            if unsaved, await Self.settleEdits?() == false {
                self.quitting = false
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            guard let shutdown = Self.shutdown else {
                self.finishQuitting()
                return
            }
            // A timer of the run loop, which fires also while the app waits to quit.
            let timer = Timer(timeInterval: Self.patience, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishQuitting() }
            }
            RunLoop.main.add(timer, forMode: .common)
            await shutdown()
            self.finishQuitting()
        }
        return .terminateLater
    }

    @MainActor private func finishQuitting() {
        guard !replied else { return }
        replied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}

/// Lets a click on a notification bring back a closed window.
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear {
            MacDelegate.openMain = { openWindow(id: MacDelegate.mainWindow) }
            // Opened at login, and the window came after the app finished launching.
            DispatchQueue.main.async { MacDelegate.closeMainWindow() }
        }
    }
}

@MainActor
struct StatusMenu: View {
    let store: MacStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var signedIn: Bool { store.phase == .signedIn }

    private func open() {
        MacDelegate.openMain = { openWindow(id: MacDelegate.mainWindow) }
        MacDelegate.showMain()
        NSApp.activate()
    }

    private var header: String {
        guard signedIn else { return L("Not signed in") }
        let parts = [store.account.name, store.account.server].filter { !$0.isEmpty }
        return parts.isEmpty ? "Cerea" : parts.joined(separator: " · ")
    }

    var body: some View {
        Text(verbatim: header)
        Divider()
        Button(L("Open Cerea")) { open() }
        Button(L("New Chat")) { open(); store.newChat() }
            .disabled(!signedIn)
        Divider()
        if let line = ComputerWords.menuLine(store.computer) { Text(verbatim: line) }
        if case .connected(let run) = store.computer.phase {
            switch run {
            case .off, .failed, .heldByAnother:
                Button(L("Start Connection")) { store.computerActions?.start() }.disabled(store.computer.busy && !store.computer.confirming)
            case .starting, .running:
                Button(L("Stop Connection")) { store.computerActions?.stop() }.disabled(store.computer.busy && !store.computer.confirming)
            }
        }
        Button(L("This Computer…")) {
            store.settingsTab = .computer
            NSApp.activate()
            openSettings()
        }
        Divider()
        Button(L("Quit Cerea")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct MacCommands: Commands {
    let store: MacStore
    @AppStorage("textSize", store: AppDefaults.current) private var textSize = TextSize.normal.rawValue
    @Environment(\.openWindow) private var openWindow

    private var signedIn: Bool { store.phase == .signedIn }

    private func show(_ then: () -> Void) {
        register()
        MacDelegate.showMain()      // it may have been closed
        then()
    }

    /// The menus are built also when the app starts without a window: a click on a notification
    /// can open one from then on.
    private func register() {
        MacDelegate.openMain = { openWindow(id: MacDelegate.mainWindow) }
    }

    var body: some Commands {
        let _ = register()
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button(L("New Chat")) { show { store.newChat() } }.keyboardShortcut("n").disabled(!signedIn)
            Button(L("New Session…")) { show { store.startSession() } }
                .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!signedIn || !store.agents.ready)
            Button(L("Attach Files…")) { show { pickFiles(store) } }.keyboardShortcut("o")
                .disabled(!signedIn || store.openHead?.readOnly == true)
        }
        CommandGroup(after: .textEditing) {
            // The same items whatever is open: a menu that swaps items keeps the key of the old one.
            Button(L("Find in Chat")) { show { if store.canFind { store.find.open() } else { store.showSearch() } } }
                .keyboardShortcut("f").disabled(!signedIn)
            Button(L("Find Next")) { show { store.find.step(1) } }.keyboardShortcut("g")
                .disabled(!store.find.shown)
            Button(L("Find Previous")) { show { store.find.step(-1) } }.keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!store.find.shown)
            Button(L("Search Chats")) { show { store.showSearch() } }.keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!signedIn)
            Button(L("Jump To…")) { show { store.paletteShown.toggle() } }.keyboardShortcut("k")
                .disabled(!signedIn || store.agents.start != nil)
        }
        CommandGroup(before: .toolbar) {
            Button(L("Reload")) { store.actions.reload(); store.agentsActions?.reload() }
                .keyboardShortcut("r").disabled(!signedIn)
            Button(store.changesShown ? L("Hide Changes") : L("Show Changes")) { show { store.toggleChanges() } }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(!signedIn || store.page != nil || store.openHead == nil || store.openHead?.readOnly == true)
            Divider()
            Button(L("Bigger Text")) { textSize = min(textSize + 1, TextSize.largest.rawValue) }.keyboardShortcut("+")
            Button(L("Smaller Text")) { textSize = max(textSize - 1, 0) }.keyboardShortcut("-")
            Button(L("Default Text Size")) { textSize = TextSize.normal.rawValue }.keyboardShortcut("0")
            Divider()
        }
        CommandMenu(L("Chat")) {
            Button(L("Needs You…")) { show { store.waitingShown = true } }.disabled(!signedIn)
            Button(L("Write a Message")) {
                show {
                    store.page = nil
                    store.artifactFills = false
                    store.focusComposer += 1
                }
            }
            .keyboardShortcut("l").disabled(!signedIn)
            Button(L("Close Panel")) { show { store.closePage() } }
                .keyboardShortcut("w", modifiers: [.command, .shift]).disabled(store.panel == nil)
            Button(store.openHead != nil ? L("Stop Session") : L("Stop Reply")) { store.stopWhatRuns() }
                .keyboardShortcut(".").disabled(!store.stoppable)
            Button(L("Try Again")) { if let id = store.lastReply { store.actions.retry(id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.page != nil || store.openHead != nil || store.lastReply == nil || !store.canRevise)
            Button(L("Copy Last Reply")) {
                let messages = store.agentSession?.transcript.messages ?? store.transcript.messages
                copyToPasteboard(messages.last { $0.role == .assistant }?.text ?? "")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(store.page != nil || store.openHead == nil && !store.lastReplyHasText)
            Divider()
            Button(L("Back")) { show { store.goBack() } }
                .keyboardShortcut("[").disabled(!signedIn || !store.canGoBack)
            Button(L("Forward")) { show { store.goForward() } }
                .keyboardShortcut("]").disabled(!signedIn || !store.canGoForward)
            Button(L("Previous Chat")) { show { store.step(-1) } }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(!signedIn)
            Button(L("Next Chat")) { show { store.step(1) } }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(!signedIn)
            Divider()
            Button(L("Rename…")) {
                show {
                    if let open = store.openHead { store.startRename(session: open.top) }
                    else { store.startRename(store.selection) }
                }
            }
            .disabled(!signedIn || store.sidebarKey == nil)
            Button(store.openHead != nil ? L("Delete Session…") : L("Delete Chat…")) {
                // A question is answered before the next one.
                guard store.confirmingDelete == nil, store.deletingChats == nil,
                      store.confirmingSessionDelete == nil, store.archivingChats == nil else { return }
                show {
                    if let open = store.openHead { store.confirmingSessionDelete = open.top }
                    else { store.confirmingDelete = store.selection }
                }
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift]).disabled(!signedIn || store.sidebarKey == nil)
        }
    }
}
