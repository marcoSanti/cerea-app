import CereaCore
import SwiftUI

struct SidebarView: View {
    @Bindable var store: MacStore
    /// The list has the keyboard: arrows, Return and Delete act on the selected chat.
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $store.search, placeholder: L("Search chats"), focus: store.focusSearch)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)
            content
            Divider()
            AccountRow(store: store)
        }
    }

    @ViewBuilder private var content: some View {
        switch store.sidebar.phase {
        case .loading:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Loading chats…")).textFont(12).foregroundStyle(Color.inkFaint)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            SidebarMessage(title: L("Chats couldn't be loaded"), button: L("Try Again")) { store.actions.reload() }
        case .loaded:
            if store.sidebar.chats.isEmpty && store.sidebar.projects.isEmpty {
                SidebarMessage(title: L("No chats yet"), button: L("New Chat")) { store.newChat() }
            } else {
                list
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if !store.search.isEmpty {
                        if store.found.isEmpty {
                            Text(L("No chats match “\(store.search)”")).textFont(12).foregroundStyle(Color.inkFaint)
                                .frame(maxWidth: .infinity).padding(.top, 24).padding(.horizontal, 8)
                        }
                        ForEach(store.found) { chat in
                            ChatRow(store: store, chat: chat, subtitle: projectName(chat.projectID)) { focusList() }
                        }
                    } else {
                        if !store.sidebar.projects.isEmpty {
                            SectionHeading(title: L("Projects"))
                            ForEach(store.sidebar.projects) { project($0) }
                        }
                        ForEach(groups, id: \.bucket) { group in
                            SectionHeading(title: heading(group.bucket))
                            ForEach(group.items) { ChatRow(store: store, chat: $0) { focusList() } }
                        }
                        if store.sidebar.hasMore {
                            // Coming into view asks for the next page.
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8)
                                .id(store.sidebar.chats.count)
                                .onAppear { store.actions.loadMoreChats() }
                                .accessibilityLabel(L("Loading chats…"))
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            // A row asked to be renamed may be out of sight.
            .onChange(of: store.renaming) { _, id in if let id { proxy.scrollTo(id) } }
            .onAppear { if let id = store.renaming { proxy.scrollTo(id) } }
            // As key presses: a focused scroll view keeps the arrows from `onMoveCommand`.
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard store.renaming == nil, press.modifiers.isDisjoint(with: [.command, .option, .control, .shift])
                else { return .ignored }
                store.step(press.key == .downArrow ? 1 : -1)
                if let id = store.selection { proxy.scrollTo(id) }
                return .handled
            }
            .onKeyPress(.return) {
                guard store.renaming == nil, let id = store.selection else { return .ignored }
                store.startRename(id)
                return .handled
            }
            .onDeleteCommand { if store.renaming == nil { store.confirmingDelete = store.selection } }
        }
    }

    /// A chat was chosen: the keyboard stays with the list.
    private func focusList() {
        store.keyboard.wentElsewhere()
        listFocused = true
    }

    private var groups: [(bucket: DayBucket, items: [ChatRowState])] {
        DayBucket.group(store.sidebar.chats.filter { $0.projectID == nil }, date: \.updated)
    }

    private func heading(_ bucket: DayBucket) -> String {
        switch bucket {
        case .today: return L("Today")
        case .yesterday: return L("Yesterday")
        case .previousWeek: return L("Previous 7 Days")
        case .previousMonth: return L("Previous 30 Days")
        case .earlier: return L("Earlier")
        case let .month(year, month):
            let date = Calendar.current.date(from: DateComponents(year: year, month: month)) ?? Date()
            return date.formatted(.dateTime.month(.wide).year())
        }
    }

    private func projectName(_ id: String?) -> String? {
        store.sidebar.projects.first { $0.id == id }?.name
    }

    @ViewBuilder private func project(_ project: ProjectState) -> some View {
        let chats = store.sidebar.chats.filter { $0.projectID == project.id }
        let open = store.openProjects.contains(project.id)
        Button {
            if open { store.openProjects.remove(project.id) } else { store.openProjects.insert(project.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Image(systemName: "folder").textFont(13).foregroundStyle(Color.inkMuted)
                Text(project.name).textFont(13).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if !open, chats.contains(where: { $0.mark == .waiting }) { MarkView(mark: .waiting) }
                else if !open, chats.contains(where: { $0.mark == .live }) { MarkView(mark: .live) }
            }
            .padding(.horizontal, 6).frame(minHeight: 28)
        }
        .buttonStyle(RowButtonStyle(selected: false))
        .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
        if open {
            ForEach(chats) { ChatRow(store: store, chat: $0, indent: 22) { focusList() } }
        }
    }
}

private struct SectionHeading: View {
    let title: String
    var body: some View {
        Text(title).textFont(11, .semibold).foregroundStyle(Color.inkFaint)
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarMessage: View {
    let title: String
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Text(title).textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            Button(button, action: action)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RowButtonStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, selected: selected) }
    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        @State private var over = false
        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color.selectedFill : over ? Color.hoverFill : .clear,
                            in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .contentShape(Rectangle())
                .onHover { over = $0 }
        }
    }
}

struct MarkView: View {
    let mark: ChatRowState.Mark
    var body: some View {
        switch mark {
        case .none: EmptyView()
        case .live: LiveDot().accessibilityLabel(L("Replying"))
        case .waiting:
            Image(systemName: "hand.raised.fill").textFont(10).foregroundStyle(Color.warn)
                .help(L("Waiting for you"))
                .accessibilityLabel(L("Waiting for you"))
        }
    }
}

private struct ChatRow: View {
    @Bindable var store: MacStore
    let chat: ChatRowState
    var subtitle: String? = nil
    var indent: CGFloat = 0
    let focusList: () -> Void
    @State private var over = false
    @Environment(\.textScale) private var scale

    private var selected: Bool { store.selection == chat.id }

    var body: some View {
        Group {
            if store.renaming == chat.id {
                RenameField(title: chat.title, label: L("Title"), size: (13 * scale).rounded()) { commit($0) }
                    .padding(.leading, indent)
                    .frame(minHeight: 28)
            } else {
                row
            }
        }
        .id(chat.id)
    }

    private var row: some View {
        Button { store.select(chat.id); focusList() } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.title).textFont(13, selected ? .medium : .regular).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(Color.ink)
                    // The faint grey is too weak on the selected fill.
                    if let subtitle {
                        Text(subtitle).textFont(11).foregroundStyle(selected ? Color.inkMuted : Color.inkFaint).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if over {
                    // Room for the menu button drawn above the row.
                    Color.clear.frame(width: 18, height: 1)
                } else {
                    MarkView(mark: chat.mark)
                }
            }
            .padding(.leading, 8 + indent).padding(.trailing, 8).padding(.vertical, 4)
            .frame(minHeight: 28)
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .overlay(alignment: .trailing) {
            if over {
                Menu { menu } label: {
                    Image(systemName: "ellipsis").textFont(12, .medium).foregroundStyle(Color.inkMuted)
                        .frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .padding(.trailing, 4)
                .accessibilityLabel(L("Chat actions"))
            }
        }
        .onHover { over = $0 }
        .contextMenu { menu }
        .help(chat.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var menu: some View { ChatMenu(store: store, chat: chat) }

    private func commit(_ title: String?) {
        guard store.renaming == chat.id else { return }
        store.renaming = nil
        let new = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !new.isEmpty, new != chat.title { store.actions.rename(chat.id, new) }
    }
}

/// What can be done with a chat, in the sidebar and in the toolbar.
struct ChatMenu: View {
    let store: MacStore
    let chat: ChatRowState

    var body: some View {
        Button(L("Rename")) { store.startRename(chat.id) }
        if !store.sidebar.projects.isEmpty {
            Menu(L("Move to Project")) {
                ForEach(store.sidebar.projects) { p in
                    Button(p.name) { store.actions.move(chat.id, p.id) }.disabled(p.id == chat.projectID)
                }
                if chat.projectID != nil {
                    Divider()
                    Button(L("Remove from Project")) { store.actions.move(chat.id, nil) }
                }
            }
        }
        Divider()
        Button(L("Delete…"), role: .destructive) { store.confirmingDelete = chat.id }
    }
}

private struct AccountRow: View {
    @Bindable var store: MacStore
    @Environment(\.openSettings) private var openSettings

    private var initials: String {
        let parts = store.account.name.split { $0 == " " || $0 == "." || $0 == "_" }
        return String(parts.prefix(2).compactMap(\.first)).uppercased()
    }

    var body: some View {
        Menu {
            Button(L("Settings…")) { openSettings() }
            Divider()
            Button(L("Change Server…")) { store.actions.changeServer() }
            Button(L("Sign Out")) { store.actions.signOut() }
        } label: {
            HStack(spacing: 9) {
                Text(verbatim: initials).textFont(11, .semibold).foregroundStyle(.white)
                    .frame(width: 26, height: 26).background(Color.brandSolid, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: store.account.name).textFont(13, .medium).foregroundStyle(Color.ink).lineLimit(1)
                    Text(verbatim: store.account.server).textFont(11).foregroundStyle(Color.inkFaint)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").textFont(10).foregroundStyle(Color.inkFaint)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityLabel(L("Account: \(store.account.name)"))
    }
}
