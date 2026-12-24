import SwiftUI
import UniformTypeIdentifiers

struct MacRootView: View {
    @Bindable var store: MacStore
    @AppStorage("textSize", store: AppDefaults.current) private var textSize = TextSize.normal.rawValue
    @AppStorage("appearance", store: AppDefaults.current) private var appearance = "system"

    var body: some View {
        Group {
            switch store.phase {
            case .setup(let setup): SetupView(store: store, setup: setup)
            case .signingIn(let server): SigningInView(store: store, server: server)
            case .signedIn: MainWindow(store: store)
            }
        }
        .environment(store)
        .environment(\.textScale, (TextSize(rawValue: textSize) ?? .normal).scale)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .tint(.brand)
        .environment(\.openURL, OpenURLAction { url in
            // Only addresses a browser or mail client answers leave the app.
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { store.actions.openLink(url) }
            return .handled
        })
    }
}

private struct MainWindow: View {
    @Bindable var store: MacStore

    var body: some View {
        NavigationSplitView(columnVisibility: $store.columns) {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 380)
        } detail: {
            ChatDetail(store: store)
                .overlay(alignment: .top) {
                    if let hint = store.hint { NoticeBar(text: hint) { store.hint = nil } }
                    else if let notice = store.notice { NoticeBar(text: notice.text) { store.actions.dismissNotice() } }
                }
        }
        .environment(\.showArtifact) { store.shownArtifact = $0 }
        .sheet(item: $store.shownArtifact) { artifact in
            ArtifactSheet(artifact: artifact) { store.shownArtifact = nil }.environment(store)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { store.newChat() } label: { Label(L("New Chat"), systemImage: "square.and.pencil") }
                    .help(L("New Chat (⌘N)"))
            }
        }
        .confirmationDialog(L("Delete this chat?"),
                            isPresented: Binding(get: { store.confirmingDelete != nil },
                                                 set: { if !$0 { store.confirmingDelete = nil } }),
                            presenting: store.confirmingDelete) { id in
            Button(L("Delete"), role: .destructive) { store.actions.delete(id) }
        } message: { id in
            Text(L("“\(store.sidebar.chats.first { $0.id == id }?.title ?? "")” will be deleted on all your devices."))
        }
    }
}

private struct NoticeBar: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.danger)
            Text(verbatim: text).textFont(12).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            IconButton(symbol: "xmark", label: L("Dismiss"), size: 9, action: close)
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .card(radius: Radius.md)
        .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
        .padding(.top, 10).padding(.horizontal, 24)
    }
}

extension EnvironmentValues {
    @Entry var showArtifact: (ArtifactState) -> Void = { _ in }
}

/// The open panel for attachments, used by the composer and the menu.
@MainActor
func pickFiles(_ store: MacStore) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.prompt = L("Attach")
    // The chat it was asked for, on the chat window even from Settings.
    let chat = store.selection
    let done: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK else { return }
        if store.selection != chat { store.select(chat) }
        store.attach(panel.urls)
    }
    let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MacDelegate.mainWindow) == true && $0.isVisible }
    if let window { panel.beginSheetModal(for: window, completionHandler: done) }
    else { panel.begin(completionHandler: done) }
}
