import AppKit
import CereaCore
import SwiftUI

/// A folder's name in the sidebar: a click opens its screen.
struct FolderRowName: View {
    let store: MacStore
    let computer: String
    let folder: AgentFolder

    var body: some View {
        Button { store.page = .folder(computer: computer, folder: folder.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: folder.worktreeOf == nil ? "folder" : "arrow.triangle.branch").textFont(12)
                    .foregroundStyle(Color.inkFaint)
                Text(verbatim: folder.name).textFont(12, .medium).foregroundStyle(Color.inkMuted).lineLimit(1)
                if folder.worktreeOf != nil, let branch = folder.branch {
                    Text(verbatim: branch).textFont(10).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!store.can(.folder(computer: computer, folder: folder.id)))
        .accessibilityHint(L("Opens the folder"))
    }
}

struct FolderMenu: View {
    let store: MacStore
    let computer: AgentComputer
    let folder: AgentFolder

    var body: some View {
        let online = computer.status == .online
        Button(L("New Session…")) { store.startSession(computer: computer.id, folder: folder.id) }.disabled(!online)
        if store.can(.folder(computer: computer.id, folder: folder.id)) {
            Button(L("Open Folder")) { store.page = .folder(computer: computer.id, folder: folder.id) }
            Button(L("New Worktree…")) { store.code.sheet = .worktree(computer: computer.id, folder: folder.id) }
                .disabled(!online || !folder.isGitRepo)
            Button(L("Rename…")) { store.code.sheet = .renameFolder(computer: computer.id, folder: folder.id) }
                .disabled(!online)
            Divider()
            Button(L("Remove From List…"), role: .destructive) {
                store.code.sheet = .removeFolder(computer: computer.id, folder: folder.id)
            }
            .disabled(!online)
        }
        Button(L("Copy Path")) { copyToPasteboard(folder.path) }
    }
}

struct ComputerMenu: View {
    let store: MacStore
    let computer: AgentComputer

    var body: some View {
        Button(L("New Session…")) { store.startSession(computer: computer.id) }.disabled(computer.status != .online)
        if let context = store.pages, context.revision >= 2 {
            Button(L("Add Folder…")) { store.code.sheet = .addFolder(computer: computer.id) }
                .disabled(computer.status != .online)
            Toggle(L("Reviewer Never Answers for It"), isOn: Binding(
                get: { computer.abilities.neverReview },
                set: { on in
                    let model = ComputerActionsModel(context, computer: computer.id)
                    Task {
                        if await model.setNeverReview(on) { store.agentsActions?.reload() }
                        else if let problem = model.problem { store.notice = NoticeState(id: -1, text: LiveMapping.words(problem)) }
                    }
                }))
            Divider()
            if !computer.cloud {
                Button(L("Stop Using or Remove…"), role: .destructive) { store.code.sheet = .removeComputer(computer.id) }
            }
        }
        if computer.cloud && store.pages != nil {
            Button(L("Cloud Environments…")) { store.code.sheet = .cloud }
        }
        if let context = store.pages, context.revision >= 2, computer.status != .unconfirmed {
            Button(L("Delegate Profiles…")) { store.code.sheet = .profiles(computer: computer.id) }
        }
        if computer.galopin?.outdated == true || computer.galopin?.run != nil {
            Button(L("Upgrade galopin…")) { store.code.sheet = .upgrade(computer: computer.id) }
        }
        if let words = computer.runMode.flatMap(Self.running) {
            Button(L("How galopin Runs There…")) {
                let alert = NSAlert()
                alert.messageText = words.title
                alert.informativeText = words.help
                alert.runModal()
            }
        }
        Button(L("Open on the Web")) { store.actions.openAgentsOnTheWeb() }
    }

    /// What stopping it means there; nothing for a word a newer galopin made up.
    private static func running(_ mode: String) -> (title: String, help: String)? {
        switch mode {
        case "service": (L("Runs as a service"),
                         L("galopin starts at login and restarts if it stops. To stop or remove it, run 'galopin service uninstall' on that computer; 'galopin status' shows how it is running."))
        case "system_service": (L("Runs as a system service"),
                                L("galopin runs as a systemd system unit (galopin.service). Stop it on that computer with 'sudo systemctl stop galopin'; remove it with 'sudo systemctl disable --now galopin' and by deleting its unit file."))
        case "terminal": (L("Runs in a terminal"),
                          L("galopin was started with 'galopin run' and stays up while that terminal is open. To keep it running at login, run 'galopin service install' on that computer."))
        case "desktop_app": (L("Runs in the Cerea desktop app"),
                             L("galopin runs while the Cerea desktop app is open on that computer. To stop it, quit the app or press Stop in it."))
        case "mac_app": (L("Runs under the retired Cerea connector"),
                         L("Install the Cerea desktop app instead; then quit the connector from the menu bar and delete it."))
        case "docker": (L("Runs in a container"),
                        L("galopin runs in a Docker container. Stop it with 'docker stop' and remove it with 'docker rm'."))
        default: nil
        }
    }
}

struct AddFolderSheet: View {
    let store: MacStore
    let computer: String
    /// Set where the folder is wanted by another sheet: that one is told, and nothing else moves.
    var onAdded: ((String) -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    @State private var model: AddFolderModel?

    var body: some View {
        CodeSheetFrame(title: L("Add a folder"), width: 520) {
            let found = store.agents.computer(computer)
            Text(L("A folder on \(found?.name ?? "") that agents may work in.")).textFont(12).foregroundStyle(Color.inkMuted)
            if let roots = found?.abilities.roots, !roots.isEmpty {
                let list = roots.joined(separator: ", ")
                Text(L("Allowed: \(list)")).textFont(11).foregroundStyle(Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let model { fields(model) }
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Cancel")) { if let onCancel { onCancel() } else { store.code.sheet = nil } }
                .keyboardShortcut(.cancelAction)
            Button(L("Add Folder")) { add() }.keyboardShortcut(.defaultAction).disabled(model?.ready != true)
        }
        .task {
            guard let context = store.pages else { return }
            let made = AddFolderModel(context, computer: computer)
            model = made
            await made.complete()
        }
    }

    private func add() {
        Task {
            guard let made = await model?.add() else { return }
            store.agentsActions?.reload()
            if let onAdded { return onAdded(made.id) }
            store.code.sheet = nil
            store.page = .folder(computer: computer, folder: made.id)
        }
    }

    @ViewBuilder private func fields(_ model: AddFolderModel) -> some View {
        @Bindable var bound = model
        TextField(L("Path of the folder"), text: $bound.path)
            .textFieldStyle(.roundedBorder).textFont(13, design: .monospaced)
            .onSubmit { add() }
            .task(id: model.path) {
                // Not a request for every letter.
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !Task.isCancelled { await model.complete() }
            }
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(model.suggestions) { suggestion in
                    Button { model.pick(suggestion) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: suggestion.isGitRepo == true ? "arrow.triangle.branch" : "folder")
                                .textFont(11).foregroundStyle(Color.inkMuted)
                            Text(verbatim: PlainText.visible(suggestion.path)).textFont(12).lineLimit(1)
                                .truncationMode(.head)
                            Spacer(minLength: 4)
                            if suggestion.leadsToRoot == true {
                                Image(systemName: "chevron.right").textFont(9).foregroundStyle(Color.inkFaint)
                                    .accessibilityLabel(L("Holds allowed folders"))
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                    }
                    .buttonStyle(RowButtonStyle(selected: suggestion.path == model.path))
                }
            }
        }
        .frame(height: 180)
        .card(radius: Radius.sm)
        TextField(L("Name (optional)"), text: $bound.title).textFieldStyle(.roundedBorder)
        CodeProblemLine(problem: model.problem)
    }
}

private struct FolderSheetModel {
    static func folder(_ store: MacStore, _ computer: String, _ folder: String) -> AgentFolder? {
        store.agents.computer(computer)?.folders.first { $0.id == folder }
    }
}

struct WorktreeSheet: View {
    let store: MacStore
    let computer: String
    let folderID: String
    @State private var model: FolderActionsModel?
    @State private var branch = ""
    @State private var base = ""

    var body: some View {
        let name = FolderSheetModel.folder(store, computer, folderID)?.name ?? ""
        CodeSheetFrame(title: L("New worktree of \(name)")) {
            TextField(L("Branch name"), text: $branch).textFieldStyle(.roundedBorder)
            TextField(L("Start from (optional: a branch or commit)"), text: $base).textFieldStyle(.roundedBorder)
            CodeProblemLine(problem: model?.problem)
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Create")) {
                Task {
                    guard let made = await model?.worktree(branch: branch, base: base) else { return }
                    store.code.sheet = nil
                    store.agentsActions?.reload()
                    store.page = .folder(computer: computer, folder: made.id)
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(branch.allSatisfy(\.isWhitespace) || model?.busy != false)
        }
        .task { if let context = store.pages { model = FolderActionsModel(context, computer: computer, folder: folderID) } }
    }
}

struct RenameFolderSheet: View {
    let store: MacStore
    let computer: String
    let folderID: String
    @State private var model: FolderActionsModel?
    @State private var name = ""

    var body: some View {
        CodeSheetFrame(title: L("Rename folder")) {
            TextField(L("Name"), text: $name).textFieldStyle(.roundedBorder)
            Text(L("The folder on the computer keeps its name.")).textFont(11).foregroundStyle(Color.inkFaint)
            CodeProblemLine(problem: model?.problem)
        } buttons: {
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Rename")) {
                Task {
                    guard await model?.rename(to: name) == true else { return }
                    store.code.sheet = nil
                    store.agentsActions?.reload()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(name.allSatisfy(\.isWhitespace) || model?.busy != false)
        }
        .task {
            name = FolderSheetModel.folder(store, computer, folderID)?.name ?? ""
            if let context = store.pages { model = FolderActionsModel(context, computer: computer, folder: folderID) }
        }
    }
}

struct RemoveFolderSheet: View {
    let store: MacStore
    let computer: String
    let folderID: String
    @State private var model: FolderActionsModel?
    @State private var worktreeToo = false

    var body: some View {
        let folder = FolderSheetModel.folder(store, computer, folderID)
        CodeSheetFrame(title: L("Remove “\(folder?.name ?? "")” from the list?")) {
            Text(L("The folder and its files stay on the computer.")).textFont(12)
                .fixedSize(horizontal: false, vertical: true)
            if folder?.worktreeOf != nil {
                Toggle(L("Also delete the worktree's folder"), isOn: $worktreeToo)
                if worktreeToo {
                    Text(L("Files git ignores in it, such as .env or build output, are deleted without asking."))
                        .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
            CodeProblemLine(problem: model?.problem)
            if model?.mayForce == true {
                Text(L("Delete anyway also loses uncommitted changes, new files, and commits in submodules that were never pushed."))
                    .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            if model?.mayForce == true && worktreeToo {
                Button(L("Delete Anyway"), role: .destructive) { remove(force: true) }.disabled(model?.busy != false)
            } else {
                Button(worktreeToo ? L("Remove and Delete") : L("Remove"), role: .destructive) { remove(force: false) }
                    .disabled(model?.busy != false)
            }
        }
        .task { if let context = store.pages { model = FolderActionsModel(context, computer: computer, folder: folderID) } }
    }

    private func remove(force: Bool) {
        Task {
            guard await model?.remove(worktreeToo: worktreeToo, force: force) == true else { return }
            store.code.sheet = nil
            if store.page == .folder(computer: computer, folder: folderID) { store.page = nil }
            store.visits.forget(.page(.folder(computer: computer, folder: folderID)))
            store.agentsActions?.reload()
        }
    }
}

struct RemoveComputerSheet: View {
    let store: MacStore
    let computer: String
    @State private var model: ComputerActionsModel?

    var body: some View {
        let name = store.agents.computer(computer)?.name ?? ""
        CodeSheetFrame(title: L("Stop using “\(name)”?")) {
            Text(L("Stop using it for agents and it stays for its connectors. Remove it and all its access ends."))
                .textFont(12).fixedSize(horizontal: false, vertical: true)
            CodeProblemLine(problem: model?.problem)
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Stop Using for Agents")) { done { await $0.stopUsing() } }.disabled(model?.busy != false)
            Button(L("Remove Computer"), role: .destructive) { done { await $0.remove() } }.disabled(model?.busy != false)
        }
        .task { if let context = store.pages { model = ComputerActionsModel(context, computer: computer) } }
    }

    private func done(_ act: @escaping (ComputerActionsModel) async -> Bool) {
        guard let model else { return }
        Task {
            guard await act(model) else { return }
            store.code.sheet = nil
            store.agentsActions?.reload()
        }
    }
}
