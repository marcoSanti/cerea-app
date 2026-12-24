import AppKit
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
    static let mainWindow = "main"
    @MainActor static var showMain: () -> Void = {}
    // Closing the window leaves the app in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if PictureRunner.folder != nil { PictureRunner.start() }
        #endif
    }
}

/// Lets a click on a notification bring back a closed window.
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear { MacDelegate.showMain = { openWindow(id: MacDelegate.mainWindow) } }
    }
}

struct StatusMenu: View {
    let store: MacStore
    @Environment(\.openWindow) private var openWindow

    private var signedIn: Bool { store.phase == .signedIn }

    private var header: String {
        guard signedIn else { return L("Not signed in") }
        let parts = [store.account.name, store.account.server].filter { !$0.isEmpty }
        return parts.isEmpty ? "Cerea" : parts.joined(separator: " · ")
    }

    var body: some View {
        Text(verbatim: header)
        Divider()
        Button(L("Open Cerea")) { openWindow(id: MacDelegate.mainWindow); NSApp.activate() }
        Button(L("New Chat")) { openWindow(id: MacDelegate.mainWindow); NSApp.activate(); store.newChat() }
            .disabled(!signedIn)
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
        openWindow(id: MacDelegate.mainWindow)      // it may have been closed
        then()
    }


    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button(L("New Chat")) { show { store.newChat() } }.keyboardShortcut("n").disabled(!signedIn)
            Button(L("Attach Files…")) { show { pickFiles(store) } }.keyboardShortcut("o").disabled(!signedIn)
        }
        CommandGroup(after: .textEditing) {
            Button(L("Search Chats")) { show { store.showSearch() } }.keyboardShortcut("f").disabled(!signedIn)
        }
        CommandGroup(before: .toolbar) {
            Button(L("Reload")) { store.actions.reload() }.keyboardShortcut("r").disabled(!signedIn)
            Divider()
            Button(L("Bigger Text")) { textSize = min(textSize + 1, TextSize.largest.rawValue) }.keyboardShortcut("+")
            Button(L("Smaller Text")) { textSize = max(textSize - 1, 0) }.keyboardShortcut("-")
            Button(L("Default Text Size")) { textSize = TextSize.normal.rawValue }.keyboardShortcut("0")
            Divider()
        }
        CommandMenu(L("Chat")) {
            Button(L("Write a Message")) { show { store.focusComposer += 1 } }.keyboardShortcut("l").disabled(!signedIn)
            Button(L("Stop Reply")) { store.actions.stop() }.keyboardShortcut(".").disabled(!store.composer.streaming)
            Button(L("Try Again")) { if let id = store.lastReply { store.actions.retry(id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(store.lastReply == nil || !store.canRevise)
            Button(L("Copy Last Reply")) {
                copyToPasteboard(store.transcript.messages.last { $0.role == .assistant }?.text ?? "")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!store.lastReplyHasText)
            Divider()
            Button(L("Previous Chat")) { show { store.step(-1) } }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(!signedIn)
            Button(L("Next Chat")) { show { store.step(1) } }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(!signedIn)
            Divider()
            Button(L("Rename…")) { show { store.startRename(store.selection) } }
                .disabled(!signedIn || store.selection == nil)
            Button(L("Delete Chat…")) { show { store.confirmingDelete = store.selection } }
                .keyboardShortcut(.delete, modifiers: [.command, .shift]).disabled(!signedIn || store.selection == nil)
        }
    }
}
