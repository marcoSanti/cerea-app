import CereaCore
import SwiftUI
import UniformTypeIdentifiers

struct ChatDetail: View {
    @Bindable var store: MacStore
    @State private var dropping = false
    /// The chat whose moment of grace is over (`ChatOpening.grace`).
    @State private var waited: String?? = nil

    private var title: String { store.selection == nil ? L("New Chat") : store.selectedRow?.title ?? "Cerea" }
    /// Only the chat that is selected is ever shown.
    private var pane: ChatOpening {
        ChatOpening.of(chosen: store.selection, shown: store.transcript.chat, ready: store.transcript.phase == .ready,
                    failed: store.transcript.phase == .failed, waited: waited == .some(store.selection))
    }
    private var isNew: Bool { store.selection == nil && store.transcript.messages.isEmpty && pane == .transcript }

    var body: some View {
        VStack(spacing: 0) {
            if store.connection != .online { ConnectionBanner(store: store) }
            if !isNew { ChatProjectBar(store: store) }
            if isNew {
                NewChatView(store: store)
            } else {
                switch pane {
                case .held:
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loading:
                    ProgressView(L("Loading the chat…")).controlSize(.small).textFont(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    PlaceholderView(symbol: "exclamationmark.triangle", title: L("This chat couldn't be loaded"),
                                    detail: L("Check the connection and try again."), button: L("Try Again")) {
                        store.actions.open(store.selection)
                    }
                case .transcript:
                    TranscriptView(store: store)
                        // A new view per chat: folds and scroll position do not carry over.
                        .id(store.selection.map { store.renamedChats[$0] ?? $0 })
                }
                // Also while held or loading, so that nothing at the bottom goes away and comes back.
                // Sending waits until the chat is read (`MacStore.opening`).
                if pane != .failed {
                    ModelNotices(store: store)
                        .frame(maxWidth: Metrics.column)
                        .padding(.horizontal, Metrics.gutter)
                    ComposerView(store: store)
                        .frame(maxWidth: Metrics.column)
                        .padding(.horizontal, Metrics.gutter).padding(.bottom, 14).padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ChatBackdrop())
        .overlay { if dropping || store.dropTargeted { DropTarget() } }
        .dropDestination(for: URL.self) { urls, _ in
            store.attach(urls)
            return true
        } isTargeted: { dropping = $0 }
        .task(id: store.selection) {
            let chat = store.selection
            try? await Task.sleep(for: ChatOpening.grace)
            if !Task.isCancelled { waited = .some(chat) }
        }
        .navigationTitle(title)
        .modifier(ChatSheets(store: store))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { InThisChatButton(store: store) }
            ToolbarItem(placement: .primaryAction) { ChatActionsMenu(store: store) }
        }
    }
}

private struct DropTarget: View {
    var body: some View {
        ZStack {
            Color.page.opacity(0.95)
            VStack(spacing: 10) {
                Image(systemName: "paperclip").textFont(26)
                Text(L("Drop files to attach")).textFont(15, .medium)
            }.foregroundStyle(Color.brand)
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Color.brandSolid, lineWidth: 2).padding(8))
        .allowsHitTesting(false)
    }
}

struct ConnectionBanner: View {
    @Bindable var store: MacStore
    var body: some View {
        HStack(spacing: 8) {
            if store.connection == .connecting {
                ProgressView().controlSize(.small)
                Text(L("Connecting…"))
            } else {
                Image(systemName: "wifi.slash").foregroundStyle(Color.warn)
                Text(L("You're offline. Showing what was already loaded."))
                Button(L("Try Again")) { store.actions.reload() }.buttonStyle(AppButtonStyle())
            }
        }
        .textFont(12)
        .padding(.vertical, 7).frame(maxWidth: .infinity)
        .background(Color.sunken)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }
}

struct PlaceholderView: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var button: String? = nil
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).textFont(30, .light).foregroundStyle(Color.inkFaint).padding(.bottom, 4)
            Text(title).textFont(15, .semibold)
            if let detail { Text(detail).textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center) }
            if let button { Button(button, action: action).padding(.top, 8) }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A new chat: the greeting, a few ways to start, and the composer in the middle.
private struct NewChatView: View {
    @Bindable var store: MacStore

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // The greeting's mark at the web interface's size: 40 high.
                Image("Mountain").resizable().scaledToFit().frame(width: 121, height: 40).accessibilityHidden(true)
                Text(verbatim: "Cerea").textFont(30, .semibold).padding(.top, 6).padding(.bottom, 26)
                    .accessibilityAddTraits(.isHeader)
                Flow(spacing: 4, alignment: .center) {
                    ForEach(store.starters) { s in
                        Button { store.start(s) } label: {
                            Label(s.title, systemImage: s.symbol).textFont(13).padding(.horizontal, 10).padding(.vertical, 6)
                        }
                        .buttonStyle(QuietButtonStyle(round: true))
                    }
                }
                .padding(.bottom, 10)
                ModelNotices(store: store)
                ComposerView(store: store)
                Text(verbatim: store.account.caveat ?? L("The assistant can make mistakes. Check important information."))
                    .textFont(11).foregroundStyle(Color.inkFaint).padding(.top, 10)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: Metrics.column)
            .padding(Metrics.gutter)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
