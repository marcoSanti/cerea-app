import AppKit
import CereaCore
import SwiftUI

struct SidebarView: View {
    @Bindable var store: MacStore
    /// The list has the keyboard: arrows, Return and Delete act on the selected chat.
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $store.search,
                        placeholder: store.agents.hidden ? L("Search chats") : L("Search chats and sessions"),
                        focus: store.focusSearch)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)
            content
            if store.picked.count > 1 {
                Divider()
                PickedBar(store: store)
            }
            WaitingRow(store: store)
            Divider()
            AccountRow(store: store)
        }
        .modifier(SidebarSurface())
        // What is no longer listed is no longer chosen.
        .onChange(of: store.sidebar.chats.map(\.id)) { _, _ in if store.search.isEmpty { store.picked.keep(only: store.sidebar.chats.map(\.id)) } }
        .onChange(of: store.search) { _, _ in store.picked.clear() }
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
            if store.sidebar.chats.isEmpty && store.sidebar.projects.isEmpty && store.agents.hidden && !store.can(.chats) {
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
                        let sessions = store.foundSessions
                        if store.found.isEmpty && sessions.isEmpty {
                            Text(store.agents.hidden ? L("No chats match “\(store.search)”") : L("Nothing matches “\(store.search)”"))
                                .textFont(12).foregroundStyle(Color.inkFaint)
                                .frame(maxWidth: .infinity).padding(.top, 24).padding(.horizontal, 8)
                        }
                        ForEach(store.found) { chat in
                            ChatRow(store: store, chat: chat, subtitle: projectName(chat.projectID)) { focusList() }
                        }
                        if !sessions.isEmpty {
                            SectionHeading(title: L("Agent Sessions"))
                            ForEach(sessions) { row in
                                SessionListRow(store: store, row: row, inSearch: true) { focusList() }
                            }
                        }
                    } else {
                        PageRows(store: store)
                        projects
                        if store.can(.agentsStart) || !store.agents.hidden {
                            ComputersSection(store: store) { focusList() }
                        }
                        let groups = self.groups
                        ForEach(groups, id: \.bucket) { group in
                            // The first stands further off: it parts the list from the rows above it.
                            SectionHeading(title: heading(group.bucket), first: group.bucket == groups.first?.bucket)
                                .modifier(DropOut(store: store))
                            ForEach(group.items) { entry in
                                switch entry {
                                case .chat(let chat):
                                    ChatRow(store: store, chat: chat, projectBadge: projectName(chat.projectID)) { focusList() }
                                        .modifier(DropOut(store: store))
                                case .session(let row): SessionListRow(store: store, row: row) { focusList() }
                                }
                            }
                        }
                        if store.sidebar.hasMore && store.sidebar.moreFailed {
                            VStack(spacing: 4) {
                                Text(L("Older chats couldn't be loaded.")).textFont(12).foregroundStyle(Color.inkFaint)
                                Button(L("Try Again")) { store.actions.loadMoreChats() }.buttonStyle(.link).textFont(12)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                        } else if store.sidebar.hasMore {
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
            .onChange(of: store.renamingSession) { _, rename in
                if let rename { proxy.scrollTo(SessionRowID(ref: rename.ref, inComputers: rename.inComputers)) }
            }
            .onAppear { if let id = store.renaming { proxy.scrollTo(id) } }
            // As key presses: a focused scroll view keeps the arrows from `onMoveCommand`.
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard !renamingSomething, press.modifiers.isDisjoint(with: [.command, .option, .control])
                else { return .ignored }
                // With ⇧ several chats are chosen.
                if press.modifiers.contains(.shift) {
                    let by = press.key == .downArrow ? 1 : -1
                    var open: String? = nil
                    if case .chat(let id) = store.sidebarKey { open = id }
                    if let id = store.picked.step(by, in: store.shownChats, open: open) { proxy.scrollTo(id) }
                    return .handled
                }
                store.picked.clear()
                store.step(press.key == .downArrow ? 1 : -1)
                switch store.sidebarKey {
                case .chat(let id): proxy.scrollTo(id)
                case .session(let ref):
                    let listed = !store.search.isEmpty || AgentSidebar.listed(store.knownSessions).contains { $0.id == ref }
                    proxy.scrollTo(SessionRowID(ref: ref, inComputers: !listed))
                case nil: break
                }
                return .handled
            }
            .onKeyPress(.return) {
                guard !renamingSomething else { return .ignored }
                switch store.sidebarKey {
                case .chat(let id): store.startRename(id)
                case .session(let ref): store.startRename(session: ref)
                case nil: return .ignored
                }
                return .handled
            }
            .onExitCommand { store.picked.clear() }
            .onDeleteCommand {
                guard !renamingSomething else { return }
                if store.picked.count > 1 { store.deletingChats = store.pickedChats; return }
                switch store.sidebarKey {
                case .chat(let id): store.confirmingDelete = id
                case .session(let ref): store.confirmingSessionDelete = ref
                case nil: break
                }
            }
        }
    }

    private var renamingSomething: Bool { store.renaming != nil || store.renamingSession != nil }

    /// A row was chosen: the keyboard stays with the list.
    private func focusList() {
        store.keyboard.wentElsewhere()
        listFocused = true
    }

    private var groups: [(bucket: DayBucket, items: [SidebarEntry])] {
        DayBucket.group(AgentSidebar.entries(chats: store.sidebar.chats,
                                             sessions: store.knownSessions),
                        date: \.updated)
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

    /// The projects and the chats in them, closed until the user opens it.
    @ViewBuilder private var projects: some View {
        let listed = store.sidebar.projects
        if store.can(.projects) || !listed.isEmpty {
            BranchRow(title: L("Projects"), symbol: "folder", open: $store.projectsOpen,
                      selected: store.page == .projects,
                      show: store.can(.projects) ? { store.page = .projects } : nil) { EmptyView() }
            if store.projectsOpen {
                if listed.isEmpty {
                    Text(L("No projects yet")).textFont(12).foregroundStyle(Color.inkFaint)
                        .padding(.leading, 30).frame(minHeight: 26)
                }
                ForEach(listed) { project($0) }
            }
        }
    }

    @ViewBuilder private func project(_ project: ProjectState) -> some View {
        let chats = store.sidebar.chats.filter { $0.projectID == project.id }
        ProjectFolderRow(store: store, project: project, chats: chats)
        if store.openProjects.contains(project.id) {
            ForEach(chats) { ChatRow(store: store, chat: $0, indent: 32, inFolder: true) { focusList() } }
        }
    }
}

/// "Projects" and "Computers": a page as the rows above them, and with the arrow at its end a branch
/// that opens in place.
private struct BranchRow<Note: View>: View {
    let title: String
    let symbol: String
    @Binding var open: Bool
    let selected: Bool
    /// Opens the page; where there is none, the name opens and closes the branch.
    let show: (() -> Void)?
    /// Beside the arrow.
    @ViewBuilder let note: () -> Note
    @State private var over = false

    var body: some View {
        HStack(spacing: 4) {
            Button { if let show { show() } else { open.toggle() } } label: {
                Label(title, systemImage: symbol).textFont(13).lineLimit(1).padding(.leading, 8)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(show != nil ? "" : open ? L("Expanded") : L("Collapsed"))
            note()
            Button { open.toggle() } label: {
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 24).frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? L("Collapse \(title)") : L("Expand \(title)"))
            .accessibilityLabel(open ? L("Collapse \(title)") : L("Expand \(title)"))
        }
        .background(selected ? Color.selectedFill : over ? Color.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .onHover { over = $0 }
    }
}

/// A project's row: opens and closes its chats, and takes chats dropped on it.
private struct ProjectFolderRow: View {
    @Bindable var store: MacStore
    let project: ProjectState
    let chats: [ChatRowState]
    @State private var dropping = false

    var body: some View {
        let open = store.openProjects.contains(project.id)
        HStack(spacing: 0) {
            Button { toggle(open) } label: {
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 22).frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? L("Collapse \(project.name)") : L("Expand \(project.name)"))
            Button {
                // Where there are no pages the name opens and closes the folder.
                if store.can(.project(project.id)) { store.showProject(project.id) } else { toggle(open) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder").textFont(13).foregroundStyle(Color.inkMuted)
                    Text(project.name).textFont(13).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    let theirs = chats.compactMap { store.agents.chatMarks[$0.id] }
                    if !open, chats.contains(where: { $0.mark == .waiting }) || theirs.contains(.needsYou) {
                        MarkView(mark: .waiting)
                    } else if !open, chats.contains(where: { $0.mark == .live }) || theirs.contains(.working) {
                        MarkView(mark: .live)
                    }
                }
                .padding(.trailing, 6).frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 8)
        .modifier(HoverRow(selected: store.page == .project(project.id),
                           add: store.pages == nil ? nil : { store.newChat(inProject: project.id) }))
        .contextMenu {
            if store.can(.project(project.id)) {
                Button(L("Open Project")) { store.showProject(project.id) }
                Button(L("New Chat in Project")) { store.newChat(inProject: project.id) }
                Button(L("Copy Link")) { store.copyLink(.project(project.id)) }
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.brandSolid, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: ChatDrag.self) { drags, _ in
            store.drop(drags.flatMap(\.ids), on: project.id)
            return true
        } isTargeted: { dropping = $0 }
        .help(project.name)
    }

    private func toggle(_ open: Bool) {
        if open { store.openProjects.remove(project.id) } else { store.openProjects.insert(project.id) }
    }
}

/// The fill of a row that holds more than one button.
private struct HoverRow: ViewModifier {
    let selected: Bool
    /// The "+" at the end of the row, shown under the pointer.
    let add: (() -> Void)?
    @State private var over = false

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if let add, over {
                IconButton(symbol: "plus", label: L("New Chat in Project"), size: 11, action: add)
            }
        }
            .background(selected ? Color.selectedFill : over ? Color.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .onHover { over = $0 }
    }
}

/// A project's chat dragged from its folder back to the list leaves the project.
private struct DropOut: ViewModifier {
    let store: MacStore

    func body(content: Content) -> some View {
        content.dropDestination(for: ChatDrag.self) { drags, _ in
            let ids = drags.filter { !$0.fromList }.flatMap(\.ids)
            store.drop(ids, on: nil)
            return !ids.isEmpty
        }
    }
}

/// Under the list while several chats are chosen.
private struct PickedBar: View {
    @Bindable var store: MacStore

    var body: some View {
        let chats = store.pickedChats
        HStack(spacing: 8) {
            Text(L("\(String(chats.count)) selected")).textFont(12, .medium).lineLimit(1)
            Spacer(minLength: 4)
            IconButton(symbol: "archivebox", label: L("Archive"), size: 13) { store.archive(chats) }
            IconButton(symbol: "trash", label: L("Delete…"), size: 13) { store.deletingChats = chats }
            IconButton(symbol: "xmark", label: L("Clear Selection"), size: 11) { store.picked.clear() }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }
}

private struct SectionHeading: View {
    let title: String
    var first = false
    var body: some View {
        Text(title).textFont(11, .semibold).foregroundStyle(Color.inkFaint)
            .padding(.horizontal, 8).padding(.top, first ? 24 : 14).padding(.bottom, 4)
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
    /// The chat's project, where the row is not under it.
    var projectBadge: String? = nil
    var indent: CGFloat = 0
    var inFolder = false
    let focusList: () -> Void
    @State private var over = false
    @Environment(\.textScale) private var scale

    private var picked: Bool { store.picked.contains(chat.id) }
    private var selected: Bool { store.picked.isEmpty ? store.sidebarKey == .chat(chat.id) : picked }
    /// What the sessions this chat started are doing.
    private var sessions: AgentRow.Mark { store.agents.hidden ? AgentRow.Mark.none : store.agents.chatMarks[chat.id] ?? AgentRow.Mark.none }
    private var unread: Bool { chat.unread && store.selection != chat.id }

    var body: some View {
        Group {
            if store.renaming == chat.id && store.renamingInFolder == inFolder {
                RenameField(title: chat.title, label: L("Title"), size: (13 * scale).rounded()) { commit($0) }
                    .padding(.leading, indent)
                    .frame(minHeight: 28)
            } else {
                row
            }
        }
        // The same chat can be in the list and under its project: each row has its own id.
        .id(inFolder ? "folder/" + chat.id : chat.id)
    }

    private var row: some View {
        Button(action: clicked) {
            HStack(spacing: 6) {
                if unread {
                    Circle().fill(Color.brandSolid).frame(width: 6, height: 6)
                        .help(L("Unread"))
                        .accessibilityLabel(L("Unread"))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.title).textFont(13, selected || unread ? .medium : .regular).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(Color.ink)
                    // The faint grey is too weak on the selected fill.
                    if let subtitle {
                        Text(subtitle).textFont(11).foregroundStyle(selected ? Color.inkMuted : Color.inkFaint).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if let projectBadge, !over {
                    PlaceBadge(name: projectBadge, symbol: "folder", named: chat.mark == .none && sessions == .none,
                               selected: selected, label: L("Project: \(projectBadge)"))
                }
                if over {
                    // Room for the menu button drawn above the row.
                    Color.clear.frame(width: 18, height: 1)
                } else if sessions != .none && chat.mark != .waiting {
                    SessionMarkView(mark: sessions, words: true)
                } else {
                    MarkView(mark: chat.mark)
                }
            }
            .padding(.leading, 8 + indent).padding(.trailing, 8).padding(.vertical, 4)
            .frame(minHeight: 28)
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            store.startRename(chat.id)
            store.renamingInFolder = inFolder
        })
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
        .draggable(ChatDrag(ids: picked ? store.pickedChats.map(\.id) : [chat.id], fromList: !inFolder)) {
            Text(verbatim: picked && store.picked.count > 1 ? L("\(String(store.picked.count)) selected") : chat.title)
                .textFont(12).lineLimit(1).padding(6)
        }
        .onHover { over = $0 }
        .contextMenu { menu }
        .help(chat.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityAction(named: Text(picked ? L("Deselect") : L("Select"))) { choose() }
    }

    /// Chooses the row, or no longer: what ⌘-click does, without a mouse.
    private func choose() {
        store.picked.toggle(chat.id, open: store.page == nil && store.openHead == nil ? store.selection : nil)
    }

    /// A click opens; with ⌘ or ⇧ it chooses several.
    private func clicked() {
        let keys = NSApp.currentEvent?.modifierFlags ?? []
        let open = store.page == nil && store.openHead == nil ? store.selection : nil
        if keys.contains(.command) { store.picked.toggle(chat.id, open: open) }
        else if keys.contains(.shift) { store.picked.extend(to: chat.id, in: store.shownChats, open: open) }
        else { store.select(chat.id) }
        focusList()
    }

    @ViewBuilder private var menu: some View {
        Button(picked ? L("Deselect") : L("Select")) { choose() }
        Divider()
        if picked && store.picked.count > 1 {
            PickedChatsMenu(store: store, chats: store.pickedChats)
        } else {
            ChatMenu(store: store, chat: chat, rename: {
                store.startRename(chat.id)
                store.renamingInFolder = inFolder
            })
        }
    }

    private func commit(_ title: String?) {
        guard store.renaming == chat.id else { return }
        store.renaming = nil
        let new = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !new.isEmpty, new != chat.title { store.actions.rename(chat.id, new) }
    }
}

/// What a session's row is found by, to scroll to it: it can be in the list and under "Computers".
/// Where a chat or session belongs, at the end of its row: its project or its computer.
private struct PlaceBadge: View {
    let name: String
    let symbol: String
    /// Beside a mark there is no room for a name that can be read: the symbol alone, with the name in its help.
    let named: Bool
    let selected: Bool
    let label: String
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).textFont(9)
            if named {
                Capped(cap: 70 * scale) {
                    Text(verbatim: name).textFont(11).lineLimit(1).truncationMode(.tail)
                }
            }
        }
        // The faint grey is too weak on the selected fill.
        .foregroundStyle(selected ? Color.inkMuted : Color.inkFaint)
        .help(name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

private struct SessionRowID: Hashable {
    var ref: AgentRef
    var inComputers: Bool
}

private struct SessionListRow: View {
    @Bindable var store: MacStore
    let row: AgentRow
    /// Under its computer and folder, whose names it needn't repeat.
    var inComputers = false
    /// In the search results the computer's whole name is under the title, as a chat's project is.
    var inSearch = false
    var indent: CGFloat = 0
    var startedByParent = false
    let focusList: () -> Void
    @State private var over = false
    @Environment(\.textScale) private var scale

    private var selected: Bool { store.sidebarKey == .session(row.id) }

    var body: some View {
        Group {
            if store.renamingSession == SessionRename(ref: row.id, inComputers: inComputers) {
                RenameField(title: row.title, label: L("Title"), size: (13 * scale).rounded()) {
                    store.renameSession(row.id, to: $0)
                }
                .padding(.leading, indent)
                .frame(minHeight: 28)
            } else {
                button
            }
        }
        .id(SessionRowID(ref: row.id, inComputers: inComputers))
    }

    private var button: some View {
        Button { store.openSession(row.id); focusList() } label: {
            HStack(spacing: 6) {
                if startedByParent {
                    Image(systemName: "arrow.turn.down.right").textFont(10).foregroundStyle(Color.inkFaint)
                        .accessibilityLabel(L("Started by the session above"))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title).textFont(13, selected ? .medium : .regular).lineLimit(1)
                        .truncationMode(.tail).foregroundStyle(Color.ink)
                    if inSearch {
                        HStack(spacing: 4) {
                            Image(systemName: "desktopcomputer").textFont(9).accessibilityHidden(true)
                            Text(verbatim: row.computer).textFont(11).lineLimit(1)
                        }
                        .foregroundStyle(selected ? Color.inkMuted : Color.inkFaint)
                    }
                }
                Spacer(minLength: 2)
                if !inComputers && !inSearch && !over {
                    PlaceBadge(name: row.computer, symbol: "desktopcomputer", named: row.mark == .none,
                               selected: selected, label: L("Computer: \(row.computer)"))
                }
                if over {
                    Color.clear.frame(width: 18, height: 1)
                } else {
                    SessionMarkView(mark: row.mark, words: true)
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
                .accessibilityLabel(L("Session actions"))
            }
        }
        .onHover { over = $0 }
        .contextMenu { menu }
        .help(row.title + "\n" + row.folder + " · " + row.computer)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint(L("Agent session"))
    }

    @ViewBuilder private var menu: some View {
        Button(L("Rename")) { store.startRename(session: row.id, inComputers: inComputers) }
        if store.canScheduleSessions {
            Button(L("Schedule this…")) { store.scheduleSession(row) }
        }
        if store.pages != nil {
            Button(L("Copy Link")) { store.copyLink(.session(computer: row.id.computer, agent: row.id.agent)) }
            Button(L("Permissions…")) { store.openPermissions(row.id) }
        }
        if row.canKeep {
            Button(L("Keep as Its Own Session")) { store.agentsDo { $0.keepAsOwn(row.id) } }
        }
        Divider()
        Button(L("Delete…"), role: .destructive) { store.confirmingSessionDelete = row.id }
    }
}

/// A sub-agent under its session: it is read, not written to.
private struct SubagentRow: View {
    let store: MacStore
    let node: AgentNode
    let indent: CGFloat
    let focusList: () -> Void

    private var selected: Bool { store.page == nil && store.openHead?.ref == node.id }

    var body: some View {
        Button { store.openSession(node.id); focusList() } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").textFont(10).foregroundStyle(Color.inkFaint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: node.title).textFont(12, selected ? .medium : .regular).lineLimit(1)
                        .foregroundStyle(Color.inkMuted)
                    if let from = node.from {
                        Text(verbatim: from.isEmpty ? L("Started by a session that isn't listed") : L("From \(from)"))
                            .textFont(11).lineLimit(1).foregroundStyle(Color.inkFaint)
                    }
                }
                Spacer(minLength: 2)
                SessionMarkView(mark: node.mark, words: true)
            }
            .padding(.leading, 8 + indent).padding(.trailing, 8).padding(.vertical, 3)
            .frame(minHeight: 24)
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .help(node.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityHint(L("Sub-agent"))
    }
}

/// Computers, their folders and the sessions in them, closed until the user opens it.
private struct ComputersSection: View {
    @Bindable var store: MacStore
    let focusList: () -> Void

    private var agents: AgentsViewState { store.agents }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            header
            switch agents.phase {
            case .hidden:
                if store.computersOpen {
                    // One for connectors only is there, and runs no agents.
                    quiet(agents.others.isEmpty ? L("No computers yet") : L("No computer runs agents yet"),
                          button: L("Pair a Computer…")) {
                        store.page = .agentsStart
                        // Not while the question about a changed file is up.
                        if store.page == .agentsStart { store.pairingShown = true }
                    }
                }
            case .loading:
                if store.computersOpen {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8)
                        .accessibilityLabel(L("Loading computers…"))
                }
            case .signInAgain:
                if store.computersOpen {
                    AgentsSignInCard(store: store).padding(.top, 4)
                } else {
                    quiet(L("Sign in again to see your computers"), button: L("Sign In")) { store.actions.signInAgain() }
                }
            case .failed:
                quiet(L("Computers couldn't be loaded"), button: L("Try Again")) { store.agentsActions?.reload() }
            case .ready:
                if store.computersOpen {
                    if !agents.subagents.isEmpty {
                        Toggle(L("Show Subagents"), isOn: $store.showSubagents)
                            .toggleStyle(.checkbox).textFont(12).foregroundStyle(Color.inkMuted)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                    }
                    if let context = store.pages, context.revision >= 2 {
                        CloudEntry(store: store, context: context)
                    }
                    ForEach(agents.computers) { computer($0) }
                }
            }
        }
    }

    private var header: some View {
        let open = store.computersOpen
        let online = String(agents.computers.filter { $0.status == .online }.count)
        return BranchRow(title: L("Computers"), symbol: "desktopcomputer", open: $store.computersOpen,
                         selected: store.page == .agentsStart,
                         show: store.can(.agentsStart) ? { store.page = .agentsStart } : nil) {
            if agents.ready, !open {
                // What waits in a closed branch is not lost.
                if store.knownSessions.contains(where: { $0.mark == .needsYou }) { SessionMarkView(mark: .needsYou) }
                if !agents.computers.isEmpty {
                    Text(L("\(online) online")).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1).fixedSize()
                }
            }
        }
    }

    private func quiet(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).textFont(12).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(.link).textFont(12)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }

    @ViewBuilder private func computer(_ computer: AgentComputer) -> some View {
        let open = !store.closedComputers.contains(computer.id)
        Button {
            if open { store.closedComputers.insert(computer.id) } else { store.closedComputers.remove(computer.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Image(systemName: computer.cloud ? "cloud" : "desktopcomputer").textFont(12).foregroundStyle(Color.inkMuted)
                Text(verbatim: computer.name).textFont(13, .medium).lineLimit(1)
                Spacer(minLength: 4)
                if computer.status != .online {
                    Text(computerStatusWord(computer.status)).textFont(11).fixedSize()
                        .foregroundStyle(computer.status == .offline ? Color.inkFaint : Color.warn)
                }
            }
            .padding(.leading, 12).padding(.trailing, 6).frame(minHeight: 28)
        }
        .buttonStyle(RowButtonStyle(selected: false))
        .help(computer.cloud ? L("A cloud environment. Right-click to start or stop it.") : computer.name)
        .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
        .contextMenu { ComputerMenu(store: store, computer: computer) }
        GalopinLine(store: store, computer: computer)
        if open {
            if computer.status == .unconfirmed {
                quiet(L("Confirm this computer in the web interface first."), button: L("Open on the Web")) {
                    store.actions.openAgentsOnTheWeb()
                }
            } else if computer.status == .expired, let command = computer.signInCommand {
                quiet(L("Its sign-in has run out. On that computer, run: \(command)"), button: L("Copy Command")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            } else if computer.status == .expired {
                quiet(L("This computer has to be connected again."), button: L("Open on the Web")) {
                    store.actions.openAgentsOnTheWeb()
                }
            }
            if computer.failed {
                Text(L("Couldn't be read. Showing what was last heard.")).textFont(11).foregroundStyle(Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 30)
            }
            ForEach(computer.folders) { folder($0, of: computer) }
        }
    }

    @ViewBuilder private func folder(_ folder: AgentFolder, of computer: AgentComputer) -> some View {
        let key = computer.id + "/" + folder.id
        let open = !store.closedComputers.contains(key)
        let nodes = AgentNesting.folder(folder.id, computer: computer.id, rows: store.knownSessions,
                                        subagents: agents.ready ? agents.subagents : [],
                                        showSubagents: store.showSubagents)
        HStack(spacing: 2) {
            Button {
                if open { store.closedComputers.insert(key) } else { store.closedComputers.remove(key) }
            } label: {
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 18).frame(minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? L("Collapse \(folder.name)") : L("Expand \(folder.name)"))
            FolderRowName(store: store, computer: computer.id, folder: folder)
            if !open, !nodes.isEmpty {
                Text(verbatim: String(nodes.count)).textFont(11).foregroundStyle(Color.inkFaint)
                    .accessibilityLabel(L("Sessions: \(String(nodes.count))"))
            }
            if computer.status == .online {
                IconButton(symbol: "plus", label: L("New session in \(folder.name)"), size: 10) {
                    store.startSession(computer: computer.id, folder: folder.id)
                }
            }
        }
        .padding(.leading, 18).padding(.trailing, 4).frame(minHeight: 26)
        .help(folder.path)
        .modifier(HoverRow(selected: store.page == .folder(computer: computer.id, folder: folder.id), add: nil))
        .contextMenu { FolderMenu(store: store, computer: computer, folder: folder) }
        if open { ForEach(nodes) { nested($0) } }
    }

    /// A session and what stands under it.
    @ViewBuilder private func nested(_ node: AgentNode) -> some View {
        row(node, indent: 36)
        let all = store.openSessionChildren.contains(node.id)
        let visible = AgentNesting.visible(node, all: all, current: store.openHead?.ref)
        ForEach(visible) { row($0, indent: 50) }
        if visible.count < node.children.count || (all && node.children.count > AgentNesting.shown) {
            let more = String(node.children.count - visible.count)
            Button(all ? L("Show fewer") : L("+\(more) more")) {
                if all { store.openSessionChildren.remove(node.id) }
                else { store.openSessionChildren.insert(node.id) }
            }
            .buttonStyle(.link).textFont(11).padding(.leading, 58).frame(minHeight: 20)
        }
    }

    @ViewBuilder private func row(_ node: AgentNode, indent: CGFloat) -> some View {
        if node.kind == .subagent {
            SubagentRow(store: store, node: node, indent: indent) { focusList() }
        } else if let row = store.agents.row(node.id) {
            SessionListRow(store: store, row: row, inComputers: true, indent: indent,
                           startedByParent: node.kind == .started) { focusList() }
        }
    }
}

private struct AccountRow: View {
    @Bindable var store: MacStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @State private var usage: UsageModel? = nil

    private var initials: String {
        let parts = store.account.name.split { $0 == " " || $0 == "." || $0 == "_" }
        return String(parts.prefix(2).compactMap(\.first)).uppercased()
    }

    var body: some View {
        Menu {
            if let entry = usage?.summary, let client = store.pages?.client {
                // A glance at the figure against its limit; the whole report is on the web.
                Button { openURL(client.webPage("settings/usage")) } label: {
                    if entry.nearLimit { Label(words(entry), systemImage: "exclamationmark.triangle") }
                    else { Text(verbatim: words(entry)) }
                }
                Divider()
            }
            Button(L("Settings…")) { openSettings() }
            if let client = store.pages?.client {
                Button(L("Open in Web Browser")) { openURL(client.webPage()) }
                    .help(L("Administration and the rest the app does not do are in the web interface."))
            }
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
        .onHover { if $0 { Task { await usage?.load() } } }
        // Another sign-in has its own figures; what it offers is known a moment later.
        .task(id: offeredUsage) {
            if let pages = store.pages, usage?.context !== pages { usage = UsageModel(pages) }
            await usage?.load()
        }
    }

    private var offeredUsage: String {
        guard let pages = store.pages else { return "" }
        return "\(ObjectIdentifier(pages).hashValue) \(pages.revision) \(pages.has("usage"))"
    }

    private func words(_ entry: UsageReport.Entry) -> String {
        func figure(_ value: Double) -> String {
            entry.money ? value.formatted(.currency(code: entry.unit)) : value.formatted() + " " + entry.unit
        }
        let used = figure(entry.used ?? 0)
        let text = if let limit = entry.limit { L("\(used) of \(figure(limit))") } else { L("\(used) spent") }
        return entry.period.map { text + " " + $0 } ?? text
    }
}

/// The way to the cloud environments, shown when the server offers them to this user.
private struct CloudEntry: View {
    let store: MacStore
    let context: PageContext

    var body: some View {
        let model = store.code.model(context, "cloud") { CloudModel($0) }
        // A row that is always there, so that it is asked once whether to show it.
        VStack(spacing: 0) {
            if model.enabled {
                Button { store.code.sheet = .cloud } label: {
                    Label(L("Cloud Environments…"), systemImage: "cloud").textFont(12).foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(RowButtonStyle(selected: false))
            }
        }
        .task { await model.load() }
    }
}
