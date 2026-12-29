import CereaCore
import SwiftUI

/// The page of computers: what waits for the user, then each computer with its folders and their
/// latest sessions, and, before any is paired, what an agent is and how to start.
struct ComputersPage: View {
    let store: MacStore
    let context: PageContext
    @Environment(\.openSettings) private var openSettings
    /// The folders that show all their sessions here, having no screen of their own to open.
    @State private var expanded: Set<String> = []

    /// Nothing is paired: a computer for connectors only counts, though it runs no agents.
    private var first: Bool { store.agents.hidden && store.agents.others.isEmpty }
    private var listed: Bool { store.agents.ready || (store.agents.hidden && !first) }

    var body: some View {
        PageFrame(title: L("Computers"), stacksActions: true, actions: { actions }) {
            content
        }
        .task { store.agentsActions?.reload() }
        .sheet(isPresented: Binding(get: { store.pairingShown }, set: { store.pairingShown = $0 })) {
            PairComputerView(store: store, server: context.serverAddress) { store.pairingShown = false }
        }
    }

    @ViewBuilder private var actions: some View {
        if listed {
            HStack(spacing: 8) {
                CloudStartButton(store: store, context: context)
                Button(L("Pair a Computer…")) { store.pairingShown = true }.buttonStyle(AppButtonStyle())
                Button(L("New Session…")) { store.startSession() }.buttonStyle(AppButtonStyle(kind: .primary))
                    .disabled(!store.agents.computers.contains { $0.status == .online })
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch store.agents.phase {
        case .hidden:
            if first { firstRun } else { list }
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(L("Loading computers…"))
        case .signInAgain:
            AgentsSignInCard(store: store).frame(maxWidth: 420).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 10) {
                Text(L("Computers couldn't be loaded")).textFont(13).foregroundStyle(Color.inkMuted)
                Button(L("Try Again")) { store.agentsActions?.reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready: list
        }
    }

    private var firstRun: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "laptopcomputer").textFont(28).foregroundStyle(Color.inkFaint).accessibilityHidden(true)
                Text(L("Agents work on your computer")).textFont(17, .semibold).accessibilityAddTraits(.isHeader)
                Text(L("An agent reads your files, makes changes and runs commands on a computer you connect, and asks you before anything that matters. Connect one to start your first session."))
                    .textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("Pair a Computer…")) { store.pairingShown = true }.buttonStyle(AppButtonStyle(kind: .primary))
                Button(L("Connect This Mac…")) {
                    store.settingsTab = .computer
                    openSettings()
                }
                .buttonStyle(AppButtonStyle())
                CloudStartButton(store: store, context: context)
            }
            .frame(maxWidth: 380)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
    }

    private var list: some View {
        let overview = ComputersOverview(computers: store.agents.computers, others: store.agents.others,
                                         sessions: store.knownSessions)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(overview.unconfirmed) { pending($0) }
                if overview.allOffline {
                    Text(L("Your computers are offline. Sessions start again when one is back."))
                        .textFont(12).foregroundStyle(Color.inkMuted)
                }
                if !overview.waiting.isEmpty { waiting(overview.waiting) }
                ForEach(overview.blocks) { block($0) }
            }
            .padding(.bottom, 16)
        }
    }

    private func pending(_ block: ComputersOverview.Block) -> some View {
        let computer = block.computer
        return HStack(spacing: 8) {
            symbol(computer)
            Text(verbatim: computer.name).textFont(13, .medium).lineLimit(1)
            ResourceTag(text: L("Waiting for your approval"), color: .warn)
            Spacer(minLength: 8)
            // One for connectors only is approved in the app.
            if block.connectorsOnly && store.can(.resources(.connectors)) {
                Button(L("Open Connectors")) { store.page = .resources(.connectors) }.controlSize(.small).fixedSize()
            } else {
                Button(L("Approve on the Web…")) { store.actions.openAgentsOnTheWeb() }.controlSize(.small).fixedSize()
            }
        }
        .padding(10).card(radius: Radius.md)
        .help(computer.name)
    }

    private func waiting(_ rows: [AgentRow]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Waiting for you")).textFont(11, .semibold).foregroundStyle(Color.inkFaint)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                let name = store.agents.computer(row.id.computer)?.name ?? row.computer
                session(row, online: true, place: [name, row.folder].filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
    }

    private func block(_ block: ComputersOverview.Block) -> some View {
        let computer = block.computer
        return VStack(alignment: .leading, spacing: 8) {
            header(block)
            if !block.connectorsOnly {
                GalopinLine(store: store, computer: computer)
                if computer.status == .expired { expired(computer) }
                if computer.failed { note(L("Couldn't be read. Showing what was last heard.")) }
                if !block.folders.isEmpty {
                    ForEach(block.folders) { folder($0, of: block) }
                } else {
                    noFolders(computer)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }

    @ViewBuilder private func header(_ block: ComputersOverview.Block) -> some View {
        let computer = block.computer
        let title = HStack(spacing: 8) {
            symbol(computer)
            Text(verbatim: computer.name).textFont(13, .semibold).lineLimit(1).accessibilityAddTraits(.isHeader)
            if block.connectorsOnly { ResourceTag(text: L("Connectors only")) }
            Spacer(minLength: 8)
            Text(verbatim: status(computer)).textFont(11).lineLimit(1).fixedSize()
                .foregroundStyle(computer.status == .expired ? Color.warn
                                 : block.online ? Color.inkMuted : Color.inkFaint)
        }
        .padding(.horizontal, 2)
        .contentShape(Rectangle())
        .help(computer.name)
        if !block.connectorsOnly {
            title.contextMenu { ComputerMenu(store: store, computer: computer) }
        } else if store.can(.resources(.connectors)) {
            title.contextMenu { Button(L("Open Connectors")) { store.page = .resources(.connectors) } }
        } else {
            title
        }
    }

    @ViewBuilder private func symbol(_ computer: AgentComputer) -> some View {
        if computer.cloud {
            Image(systemName: "cloud").foregroundStyle(Color.inkMuted).accessibilityLabel(L("Cloud environment"))
        } else {
            Image(systemName: computer.browser ? "globe" : "desktopcomputer").foregroundStyle(Color.inkMuted)
                .accessibilityHidden(true)
        }
    }

    private func status(_ computer: AgentComputer) -> String {
        guard computer.status == .offline, let seen = computer.lastSeen else { return computerStatusWord(computer.status) }
        let when = seen.formatted(.relative(presentation: .named))
        return L("Last seen \(when)")
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).textFont(11).foregroundStyle(Color.inkFaint)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
    }

    @ViewBuilder private func expired(_ computer: AgentComputer) -> some View {
        if let command = computer.signInCommand {
            note(L("Its sign-in has run out. On that computer, run: \(command)"))
            Button(L("Copy Command")) { copyToPasteboard(command) }.controlSize(.small)
        } else {
            note(L("This computer has to be connected again."))
            Button(L("Open on the Web")) { store.actions.openAgentsOnTheWeb() }.controlSize(.small)
        }
    }

    @ViewBuilder private func noFolders(_ computer: AgentComputer) -> some View {
        if computer.reading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                .accessibilityLabel(L("Loading folders…"))
        } else if computer.status == .online {
            if !computer.failed {
                HStack(spacing: 8) {
                    note(L("No folders yet."))
                    Button(L("Add Folder…")) { store.code.sheet = .addFolder(computer: computer.id) }
                        .controlSize(.small).fixedSize()
                        .accessibilityLabel(L("Add a folder on \(computer.name)"))
                }
            }
        } else if computer.status == .offline {
            note(L("Its folders show when it is back online."))
        }
    }

    private func folder(_ found: ComputersOverview.Folder, of block: ComputersOverview.Block) -> some View {
        let computer = block.computer
        let key = computer.id + "/" + found.id
        let all = expanded.contains(key)
        return VStack(alignment: .leading, spacing: 2) {
            if let folder = found.folder {
                folderHeader(folder, of: computer)
            } else {
                note(L("Other sessions"))
            }
            if found.sessions.isEmpty && block.online && !computer.failed {
                note(L("No sessions yet.")).padding(.leading, 20)
            }
            ForEach(all ? found.sessions : found.latest) { row in
                session(row, online: block.online).padding(.leading, 12)
            }
            if found.more > 0 {
                let screen = AppPage.folder(computer: computer.id, folder: found.id)
                let opens = found.folder != nil && store.can(screen)
                Button(all ? L("Show fewer") : L("Show All")) {
                    if opens { store.page = screen }
                    else if all { expanded.remove(key) }
                    else { expanded.insert(key) }
                }
                .buttonStyle(.link).textFont(12).padding(.leading, 22)
                .accessibilityLabel(all ? L("Show fewer") : L("Show all sessions of \(found.folder?.name ?? "")"))
            }
        }
    }

    private func folderHeader(_ folder: AgentFolder, of computer: AgentComputer) -> some View {
        let screen = AppPage.folder(computer: computer.id, folder: folder.id)
        return HStack(spacing: 8) {
            // The same row as a session's, with a sign that it opens.
            Button { store.page = screen } label: {
                HStack(spacing: 6) {
                    Image(systemName: folder.worktreeOf == nil ? "folder" : "arrow.triangle.branch").textFont(12)
                        .foregroundStyle(Color.inkFaint).accessibilityHidden(true)
                    Text(verbatim: folder.name).textFont(12, .medium).lineLimit(1).layoutPriority(1)
                    if let branch = folder.branch, !branch.isEmpty {
                        Text(verbatim: branch).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                            .accessibilityLabel(L("Branch \(branch)"))
                    }
                    Spacer(minLength: 4)
                    if store.can(screen) {
                        Image(systemName: "chevron.right").textFont(10, .semibold).foregroundStyle(Color.inkFaint)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
            }
            .buttonStyle(RowButtonStyle(selected: false))
            .disabled(!store.can(screen))
            .accessibilityHint(L("Opens the folder"))
            if computer.status == .online {
                Button(L("New Session")) { store.startSession(computer: computer.id, folder: folder.id) }
                    .controlSize(.small).fixedSize()
                    .accessibilityLabel(L("New session in \(folder.name)"))
            }
        }
        // The row's fill stands out a little, so that its icon is under the computer's.
        .padding(.leading, -6).padding(.trailing, 2).frame(minHeight: 26)
        .contentShape(Rectangle())
        .help(folder.path)
        .contextMenu { FolderMenu(store: store, computer: computer, folder: folder) }
    }

    /// One that needs the user or works says so, any other its age. `place` says where it is, for a
    /// row that stands outside its folder.
    private func session(_ row: AgentRow, online: Bool, place: String? = nil) -> some View {
        Button { store.openSession(row.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title.isEmpty ? L("New session") : row.title).textFont(13).lineLimit(1)
                    if let place { Text(verbatim: place).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1) }
                }
                Spacer(minLength: 8)
                if row.mark != .none && online {
                    SessionMarkView(mark: row.mark, words: true)
                } else if let updated = row.updated {
                    Text(updated, format: .relative(presentation: .named)).textFont(11).foregroundStyle(Color.inkFaint)
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle(selected: false))
        .opacity(online ? 1 : 0.7)
    }
}

/// Where the server offers cloud environments, a way to them.
private struct CloudStartButton: View {
    let store: MacStore
    let context: PageContext

    var body: some View {
        let model = store.code.model(context, "cloud") { CloudModel($0) }
        // Always there, so that it is asked once whether to show it.
        VStack(spacing: 0) {
            if model.enabled {
                Button(L("Cloud Environments…")) { store.code.sheet = .cloud }.buttonStyle(AppButtonStyle())
                    .fixedSize()
            }
        }
        .task { await model.load() }
    }
}
