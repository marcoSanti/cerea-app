import CereaCore
import SwiftUI

/// A folder's own screen: its sessions, and its files, changes and terminals without a session.
struct FolderPage: View {
    let store: MacStore
    let context: PageContext
    let computer: String
    let folderID: String

    private var tab: FolderTab { store.code.folderTabs[computer + "/" + folderID] ?? .sessions }

    var body: some View {
        let machine = store.agents.computer(computer)
        let folder = machine?.folders.first { $0.id == folderID }
        VStack(alignment: .leading, spacing: 0) {
            header(machine, folder)
            Divider()
            if let machine, let folder {
                content(machine, folder)
            } else {
                PlaceholderView(symbol: "folder.badge.questionmark", title: L("This folder isn't listed"),
                                detail: L("It may have been removed, or its computer is not reachable."))
            }
        }
        .navigationTitle(folder?.name ?? L("Folder"))
        .navigationSubtitle(machine?.name ?? "")
    }

    private func header(_ machine: AgentComputer?, _ folder: AgentFolder?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: folder?.name ?? "").textFont(20, .semibold).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: PlainText.visible(folder?.path ?? "")).textFont(12).foregroundStyle(Color.inkMuted)
                        .lineLimit(1).truncationMode(.head).textSelection(.enabled)
                }
                Spacer(minLength: 12)
                if let machine, let folder {
                    Button(L("New Session")) { store.startSession(computer: machine.id, folder: folder.id) }
                        .buttonStyle(AppButtonStyle(kind: .primary)).disabled(machine.status != .online)
                    Menu { FolderMenu(store: store, computer: machine, folder: folder) } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Folder actions"))
                }
            }
            if let machine, let folder {
                let tabs = FolderTab.offered(machine, folder)
                if tabs.count > 1 {
                    Picker(L("Show"), selection: Binding(get: { tab }, set: { store.code.folderTabs[computer + "/" + folderID] = $0 })) {
                        ForEach(tabs, id: \.self) { Text(verbatim: $0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder private func content(_ machine: AgentComputer, _ folder: AgentFolder) -> some View {
        if machine.status != .online && tab != .sessions {
            PlaceholderView(symbol: "desktopcomputer.trianglebadge.exclamationmark",
                            title: L("\(machine.name): \(computerStatusWord(machine.status))"),
                            detail: L("Files and terminals need the computer online."))
        } else {
            switch tab {
            case .sessions: sessions(machine, folder)
            case .changes:
                if let context = store.pages {
                    GitView(store: store, context: context, computer: machine, folderID: folder.id)
                }
            case .terminal:
                if let context = store.pages {
                    TerminalsPanel(store: store, context: context, computer: machine, folderID: folder.id)
                        .id(machine.id + "/" + folder.id)
                }
            case .files:
                if let context = store.pages {
                    FilesPanel(store: store, context: context, computer: machine, folderID: folder.id)
                }
            }
        }
    }

    @ViewBuilder private func sessions(_ machine: AgentComputer, _ folder: AgentFolder) -> some View {
        let rows = AgentSidebar.sessions(store.knownSessions, computer: machine.id, folder: folder.id)
        if rows.isEmpty {
            PlaceholderView(symbol: "terminal", title: L("No sessions here yet"),
                            detail: L("Start one and tell the agent what to do."),
                            button: machine.status == .online ? L("New Session") : nil) {
                store.startSession(computer: machine.id, folder: folder.id)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { row in
                        Button { store.openSession(row.id) } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: row.title).textFont(13).lineLimit(1)
                                Spacer(minLength: 8)
                                SessionMarkView(mark: row.mark, words: true)
                                if let updated = row.updated {
                                    Text(updated, format: .relative(presentation: .named)).textFont(11)
                                        .foregroundStyle(Color.inkFaint)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                        }
                        .buttonStyle(RowButtonStyle(selected: false))
                    }
                }
                .padding(12)
                .frame(maxWidth: 800)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

enum FolderTab: Hashable {
    case sessions, changes, files, terminal

    var title: String {
        switch self {
        case .terminal: L("Terminal")
        case .changes: L("Changes")
        case .files: L("Files")
        case .sessions: L("Sessions")
        }
    }

    static func offered(_ machine: AgentComputer, _ folder: AgentFolder) -> [FolderTab] {
        var tabs: [FolderTab] = [.sessions]
        if machine.abilities.git && folder.isGitRepo { tabs.append(.changes) }
        if machine.abilities.files { tabs.append(.files) }
        if machine.abilities.terminal { tabs.append(.terminal) }
        return tabs
    }
}
