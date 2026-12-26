import AppKit
import CereaCore
import SwiftUI

/// "All Chats": every chat, the ones a search finds with the line it found, and the archived ones.
struct ChatsPage: View {
    let store: MacStore
    let context: PageContext
    @State private var model: ChatsModel? = nil

    var body: some View {
        Group {
            if let model { ChatsList(store: store, context: context, model: model) }
            else { Color.clear }
        }
        .task {
            if model == nil { model = ChatsModel(context) }
            #if DEBUG
            if let fill = PageSamples.chats, let model { fill(model) }
            #endif
            await model?.open()
            await showAskedTab()
        }
        .onChange(of: store.chatsTab) { _, _ in Task { await showAskedTab() } }
    }

    private func showAskedTab() async {
        guard let tab = store.chatsTab, let model else { return }
        store.chatsTab = nil
        await model.show(tab)
    }
}

extension ChatRowState {
    init(_ summary: ConversationSummary) {
        self.init(id: summary.id, title: summary.title.isEmpty ? L("New Chat") : summary.title,
                  projectID: summary.projectId, updated: summary.lastActivity, unread: summary.unread == true,
                  titleByUser: summary.titleByUser == true, archived: summary.archivedAt != nil)
    }
}

private struct ChatsList: View {
    let store: MacStore
    let context: PageContext
    @Bindable var model: ChatsModel
    @State private var focusSearch = 0
    @State private var artifacts = false
    @State private var renaming: ChatRowState? = nil
    @State private var newTitle = ""
    @State private var deleting: [ChatRowState]? = nil
    @State private var archiving: [ChatRowState]? = nil

    var body: some View {
        PageFrame(title: L("All Chats"),
                  subtitle: model.tab == .archived ? L("Archived chats. Unarchive one to bring it back to the sidebar.")
                      : L("Every chat of yours, newest first.")) {
            Button(L("New Chat")) { store.newChat() }.buttonStyle(AppButtonStyle(kind: .primary))
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Picker(L("Show"), selection: shownTab) {
                        Text(L("Chats")).tag(ShownTab.chats)
                        Text(L("Archived")).tag(ShownTab.archived)
                        if context.revision >= 2 { Text(L("Artifacts")).tag(ShownTab.artifacts) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if !artifacts {
                        SearchField(text: $model.input, placeholder: L("Search chats and messages"), focus: focusSearch,
                                    submit: { Task { await model.submit() } })
                            .frame(maxWidth: 360)
                    }
                    Spacer(minLength: 0)
                }
                if artifacts {
                    ArtifactsList(store: store, context: context, projectID: nil)
                } else {
                    if !model.picked.isEmpty { selectionBar }
                    list
                }
            }
        }
        // Also for the words the search field's clear button takes away.
        .onChange(of: model.input) { _, text in if text != model.query { model.typed() } }
        .onChange(of: context.chatsRevision) { _, _ in Task { await model.reload() } }
        // "Archived Chats" from elsewhere leaves the artifacts.
        .onChange(of: store.chatsTab) { _, tab in if tab != nil { artifacts = false } }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { focusSearch += 1 } }
        .onExitCommand { model.picked.clear() }
        .alert(L("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { chat in
            TextField(L("Title"), text: $newTitle)
            Button(L("Save")) {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, title != chat.title { store.actions.rename(chat.id, title) }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let chats = deleting {
                DeleteChatsSheet(context: store.pages, ids: chats.map(\.id), name: chats.first?.title ?? "") { sessions in
                    Task {
                        let ids = chats.map(\.id)
                        let failed = await model.act(.delete, on: ids, sessions: sessions)
                        for id in ids where !failed.contains(id) { store.drafts.remove(id) }
                    }
                }
            }
        }
        .confirmationDialog(L("Archive and leave the project?"),
                            isPresented: Binding(get: { archiving != nil }, set: { if !$0 { archiving = nil } }),
                            presenting: archiving) { chats in
            Button(L("Archive")) { act(.archive, chats) }
        } message: { _ in
            Text(L("An archived chat is taken out of its project."))
        }
    }

    private enum ShownTab: Hashable { case chats, archived, artifacts }

    private var shownTab: Binding<ShownTab> {
        Binding(get: { artifacts ? .artifacts : model.tab == .archived ? .archived : .chats },
                set: { tab in
                    artifacts = tab == .artifacts
                    if artifacts { model.picked.clear() }
                    else { Task { await model.show(tab == .archived ? .archived : .chats) } }
                })
    }

    private func act(_ action: ChatAction, _ chats: [ChatRowState]) {
        Task { await model.act(action, on: chats.map(\.id)) }
    }

    private func archive(_ chats: [ChatRowState]) {
        if chats.contains(where: { $0.projectID != nil }) { archiving = chats } else { act(.archive, chats) }
    }

    private var chosen: [ChatRowState] { model.chosen.map(ChatRowState.init) }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text(L("\(String(model.picked.count)) selected")).textFont(12, .medium)
            Button(L("Select All")) { model.picked.select(model.rows.map(\.id)) }.buttonStyle(.link).textFont(12)
            Spacer(minLength: 4)
            if model.acting { ProgressView().controlSize(.small) }
            Group {
                if model.tab == .archived {
                    Button(L("Unarchive")) { act(.unarchive, chosen) }
                } else {
                    Button(L("Archive")) { archive(chosen) }
                }
                Button(L("Delete…"), role: .destructive) { deleting = chosen }
            }
            .buttonStyle(AppButtonStyle()).disabled(model.acting)
            IconButton(symbol: "xmark", label: L("Clear Selection"), size: 11) { model.picked.clear() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .card(radius: Radius.md)
    }

    private var list: some View {
        ListStates(phase: model.phase, empty: model.rows.isEmpty && !model.hasMore, nothing: nothing,
                   retry: { Task { await model.reload() } }) {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(model.rows) { summary in
                        ChatsRow(store: store, summary: summary, picked: model.picked.contains(summary.id),
                                 click: { clicked(summary) }, open: { open(summary) },
                                 choose: { model.picked.toggle(summary.id) }) {
                            menu(ChatRowState(summary))
                        }
                    }
                    footer
                }
                .padding(.bottom, 16)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if model.moreFailed {
            VStack(spacing: 4) {
                Text(L("Older chats couldn't be loaded.")).textFont(12).foregroundStyle(Color.inkFaint)
                Button(L("Try Again")) { Task { await model.more() } }.buttonStyle(AppButtonStyle())
            }
            .padding(.vertical, 8)
        } else if model.hasMore {
            ProgressView().controlSize(.small).padding(.vertical, 8)
                // Coming into view asks for the next page.
                .id(model.rows.count)
                .onAppear { Task { await model.more() } }
                .accessibilityLabel(L("Loading chats…"))
        }
    }

    private var nothing: String {
        if model.searching { return L("No chats match “\(model.query)”") }
        return model.tab == .archived ? L("No archived chats.") : L("No chats yet")
    }

    @ViewBuilder private func menu(_ chat: ChatRowState) -> some View {
        if model.picked.contains(chat.id) && model.picked.count > 1 {
            if model.tab == .archived {
                Button(L("Unarchive")) { act(.unarchive, chosen) }
            } else {
                Button(L("Archive")) { archive(chosen) }
            }
            Button(L("Delete…"), role: .destructive) { deleting = chosen }
        } else {
            ChatMenu(store: store, chat: chat, rename: {
                newTitle = chat.title
                renaming = chat
            }, delete: { deleting = [chat] })
        }
    }

    private func clicked(_ summary: ConversationSummary) {
        let keys = NSApp.currentEvent?.modifierFlags ?? []
        if keys.contains(.command) { model.picked.toggle(summary.id) }
        else if keys.contains(.shift) { model.picked.extend(to: summary.id, in: model.rows.map(\.id)) }
        else if !model.picked.isEmpty { model.picked.toggle(summary.id) }
        else { open(summary) }
    }

    /// A chat found by a line of it opens there.
    private func open(_ summary: ConversationSummary) {
        if let snippet = summary.snippet { store.actions.reveal(summary.id, snippet.messageId) }
        else { store.select(summary.id) }
    }
}

private struct ChatsRow<Menus: View>: View {
    let store: MacStore
    let summary: ConversationSummary
    let picked: Bool
    let click: () -> Void
    let open: () -> Void
    /// Chooses the row, or no longer: what ⌘-click does, without a mouse.
    let choose: () -> Void
    @ViewBuilder var menu: () -> Menus
    @State private var over = false

    private var title: String { summary.title.isEmpty ? L("New Chat") : summary.title }

    private var project: String? {
        guard let id = summary.projectId else { return nil }
        return store.sidebar.projects.first { $0.id == id }?.name ?? L("Project")
    }

    /// A model that was removed is said to be, not shown by its id.
    private var model: String? {
        guard let id = summary.model, !store.composer.models.isEmpty else { return nil }
        return store.composer.models.first { $0.id == id }?.name ?? L("Model no longer available")
    }

    var body: some View {
        Button(action: click) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if summary.unread == true {
                        Circle().fill(Color.brandSolid).frame(width: 6, height: 6).accessibilityLabel(L("Unread"))
                    }
                    Text(verbatim: title).textFont(14, .medium).foregroundStyle(Color.ink).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                HStack(spacing: 12) {
                    if let date = summary.lastActivity {
                        Text(date, format: .relative(presentation: .named))
                            .help(date.formatted(date: .complete, time: .shortened))
                    }
                    if let model { Text(verbatim: model).lineLimit(1) }
                    if let project {
                        Label(project, systemImage: "folder").lineLimit(1).labelStyle(.titleAndIcon)
                    }
                }
                .textFont(11).foregroundStyle(Color.inkMuted)
                if let snippet = summary.snippet {
                    Text(found(snippet)).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.vertical, 10).padding(.leading, 14).padding(.trailing, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: Radius.md, fill: picked ? .selectedFill : .surface,
              stroke: picked ? .brandSolid : over ? .lineStrong : .line)
        .overlay(alignment: .topTrailing) {
            Menu {
                Button(L("Open"), action: open)
                Button(picked ? L("Deselect") : L("Select"), action: choose)
                menu()
            } label: {
                Image(systemName: "ellipsis").textFont(12, .medium).foregroundStyle(Color.inkMuted)
                    .frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .padding(8)
            .accessibilityLabel(L("Chat actions"))
        }
        .onHover { over = $0 }
        .contextMenu {
            Button(L("Open"), action: open)
            Button(picked ? L("Deselect") : L("Select"), action: choose)
            menu()
        }
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityAction(named: Text(picked ? L("Deselect") : L("Select")), choose)
    }

    /// Who said it, then the line with the words found marked.
    private func found(_ snippet: ConversationSummary.Snippet) -> AttributedString {
        var out = AttributedString((snippet.from.known == .user ? L("You") : L("Assistant")) + ": ")
        for part in SnippetPart.parts(snippet) {
            var piece = AttributedString(part.text.replacingOccurrences(of: "\n", with: " "))
            if part.found {
                piece.backgroundColor = Color.brandSolid.opacity(0.22)
                piece.foregroundColor = Color.ink
            }
            out += piece
        }
        return out
    }
}
