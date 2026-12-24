import SwiftUI
import UniformTypeIdentifiers

struct ChatDetail: View {
    @Bindable var store: MacStore
    @State private var dropping = false

    private var title: String { store.selection == nil ? L("New Chat") : store.selectedRow?.title ?? "Cerea" }
    /// Only the chat that is selected is ever shown.
    private var phase: TranscriptPhase {
        store.transcript.chat == store.selection ? store.transcript.phase : .loading
    }
    private var isNew: Bool { store.selection == nil && store.transcript.messages.isEmpty && phase == .ready }

    var body: some View {
        VStack(spacing: 0) {
            if store.connection != .online { ConnectionBanner(store: store) }
            if isNew {
                NewChatView(store: store)
            } else {
                switch phase {
                case .loading:
                    ProgressView(L("Loading the chat…")).controlSize(.small).textFont(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    PlaceholderView(symbol: "exclamationmark.triangle", title: L("This chat couldn't be loaded"),
                                    detail: L("Check the connection and try again."), button: L("Try Again")) {
                        store.actions.open(store.selection)
                    }
                case .ready:
                    TranscriptView(store: store)
                        // A new view per chat: folds and scroll position do not carry over.
                        .id(store.selection.map { store.renamedChats[$0] ?? $0 })
                }
                if phase == .ready {
                    ComposerView(store: store)
                        .frame(maxWidth: Metrics.column)
                        .padding(.horizontal, Metrics.gutter).padding(.bottom, 14).padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
        .overlay { if dropping || store.dropTargeted { DropTarget() } }
        .dropDestination(for: URL.self) { urls, _ in
            store.attach(urls)
            return true
        } isTargeted: { dropping = $0 }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let row = store.selectedRow { ChatMenu(store: store, chat: row) }
                } label: {
                    Label(L("Chat actions"), systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .tint(.ink)
                .disabled(store.selectedRow == nil)
                .help(L("Chat actions"))
            }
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
                Image("Mountain").resizable().scaledToFit().frame(width: 128, height: 42).accessibilityHidden(true)
                Text(verbatim: "Cerea").textFont(30, .semibold).padding(.top, 6).padding(.bottom, 26)
                    .accessibilityAddTraits(.isHeader)
                Flow(spacing: 4, alignment: .center) {
                    ForEach(store.starters) { s in
                        Button {
                            store.drafts.offer(s.prompt, for: nil)
                            store.focusComposer += 1
                        } label: {
                            Label(s.title, systemImage: s.symbol).textFont(13).padding(.horizontal, 10).padding(.vertical, 6)
                        }
                        .buttonStyle(QuietButtonStyle(round: true))
                    }
                }
                .padding(.bottom, 10)
                ComposerView(store: store)
                Text(L("The assistant can make mistakes. Check important information."))
                    .textFont(11).foregroundStyle(Color.inkFaint).padding(.top, 10)
            }
            .frame(maxWidth: Metrics.column)
            .padding(Metrics.gutter)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
