import CereaCore
import SwiftUI

/// Computer, folder and how to start it, then what to do first. Return starts.
struct NewSessionSheet: View {
    @Bindable var store: MacStore
    @State private var height: CGFloat = 20
    @State private var served = 0
    @State private var addingFolder = false
    @Environment(\.textScale) private var scale

    var body: some View {
        if let start = store.agents.start {
            form(start)
        }
    }

    private func ready(_ start: AgentStart) -> Bool {
        start.computer != nil && start.folder != nil && start.engine != nil && !start.loading && !start.starting
            && store.agents.computer(start.computer ?? "")?.status == .online
    }

    private func begin() {
        guard let start = store.agents.start, ready(start) else { return }
        store.agentsActions?.start(store.startText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func choose(_ change: @escaping (inout AgentStart) -> Void) {
        store.agentsActions?.updateStart(change)
    }

    private func form(_ start: AgentStart) -> some View {
        let folders = store.agents.computer(start.computer ?? "")?.folders ?? []
        return VStack(alignment: .leading, spacing: 14) {
            Text(L("New Session")).textFont(16, .semibold).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                row(L("Computer")) {
                    Picker(L("Computer"), selection: Binding(get: { start.computer ?? "" }, set: { id in
                        choose { $0.computer = id; $0.folder = nil }
                    })) {
                        ForEach(store.agents.computers) { computer in
                            Text(verbatim: computer.status == .online ? computer.name
                                 : computer.name + " (" + computerStatusWord(computer.status) + ")").tag(computer.id)
                        }
                    }
                }
                row(L("Folder")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(L("Folder"), selection: Binding(get: { start.folder ?? "" },
                                                               set: { id in choose { $0.folder = id } })) {
                            if !folders.contains(where: { $0.id == start.folder }) {
                                Text(L("Choose a folder")).tag(start.folder ?? "")
                            }
                            ForEach(folders) { folder in Text(verbatim: folder.name + "  " + folder.path).tag(folder.id) }
                        }
                        if folders.isEmpty && !start.loading {
                            Text(L("No folders on this computer yet. Add one to start a session."))
                                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                        }
                        if (store.pages?.revision ?? 0) >= 2, let computer = start.computer {
                            Button(L("Add a Folder…")) { addingFolder = true }
                                .buttonStyle(.link).textFont(11)
                                .disabled(store.agents.computer(computer)?.status != .online || start.starting)
                        }
                    }
                }
                if start.engines.count > 1 {
                    row(L("Engine")) {
                        choices(L("Engine"), start.engines, start.engine) { id in choose { $0.engine = id } }
                    }
                }
                let modes = AgentModes.toStart(start.modes, permissions: start.permissions, current: start.mode)
                if !modes.isEmpty {
                    row(L("Mode")) {
                        choices(L("Mode"), modes, start.mode) { id in choose { $0.mode = id } }
                    }
                }
                if !start.models.isEmpty {
                    row(L("Model")) {
                        VStack(alignment: .leading, spacing: 4) {
                            choices(L("Model"), start.models, start.model) { id in choose { $0.model = id } }
                            if start.defaultModelMissing {
                                Text(L("Your default model is not available on this computer; it uses its own default."))
                                    .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                row(L("Title")) {
                    TextField(L("Title (optional)"), text: Binding(get: { start.title },
                                                                  set: { value in choose { $0.title = value } }))
                        .textFieldStyle(.roundedBorder).textFont(13)
                        .onSubmit { begin() }
                }
                row(L("Permissions")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(L("Permissions"), selection: Binding(get: { start.permissions },
                                                                    set: { value in choose { $0.permissions = value } })) {
                            ForEach(AgentPermissions.allCases, id: \.self) { p in Text(permissionName(p)).tag(p) }
                        }
                        .pickerStyle(.segmented)
                        Text(permissionHelp(start.permissions)).textFont(11).foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .labelsHidden()
            message
            if let problem = store.agents.startProblem {
                Label(problem, systemImage: "exclamationmark.circle").textFont(12).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if start.loading || start.starting {
                    ProgressView().controlSize(.small)
                    Text(start.starting ? L("Starting…") : L("Asking the computer…"))
                        .textFont(12).foregroundStyle(Color.inkFaint)
                }
                Spacer()
                Button(L("Cancel")) { store.agentsActions?.cancelStart() }
                    .buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Start")) { begin() }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(!ready(start))
            }
        }
        .padding(20)
        .frame(width: (520 * min(scale, 1.3)).rounded())
        .sheet(isPresented: $addingFolder) {
            if let computer = start.computer {
                AddFolderSheet(store: store, computer: computer, onAdded: { id in
                    addingFolder = false
                    choose { $0.folder = id }
                }, onCancel: { addingFolder = false })
                .environment(store)
            }
        }
    }

    private var message: some View {
        ZStack(alignment: .topLeading) {
            if store.startText.isEmpty {
                Text(L("First message (optional)")).textFont(14).foregroundStyle(Color.inkFaint)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ComposerTextView(text: $store.startText, height: $height, fontSize: (14 * scale).rounded(),
                             chat: "new-session", focus: 1, served: served, store: store, claims: false,
                             onFocus: { served = $0 }, onSend: { begin() }, onFiles: { _ in }, onPicture: { _, _ in })
                .frame(height: min(max(height, 54 * scale), 160))
        }
        .padding(10)
        .card(radius: Radius.md)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(title).textFont(12).foregroundStyle(Color.inkMuted).gridColumnAlignment(.trailing)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func choices(_ title: String, _ all: [AgentChoice], _ current: String?,
                         _ select: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { current ?? "" }, set: select)) {
            if current == nil { Text(L("Default")).tag("") }
            ForEach(all) { choice in Text(verbatim: choice.name).tag(choice.id) }
        }
    }
}
