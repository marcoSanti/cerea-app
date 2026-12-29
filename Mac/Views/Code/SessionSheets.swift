import CereaCore
import SwiftUI

extension View {
    /// The sheets of the screens about code.
    func codeSheets(_ store: MacStore) -> some View { modifier(CodeSheets(store: store)) }
}

private struct CodeSheets: ViewModifier {
    @Bindable var store: MacStore

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { store.code.sheet }, set: { store.code.sheet = $0 })) { sheet in
            Group {
                switch sheet {
                case .permissions(let ref): PermissionsSheet(store: store, ref: ref)
                case .connectors(let ref): SessionConnectorsSheet(store: store, ref: ref)
                case .fork(let ref, let upto): ForkSheet(store: store, ref: ref, upto: upto)
                case .undo(let ref, let message, let text): UndoSheet(store: store, ref: ref, message: message, text: text)
                case .tryAgain(let ref, let message, let text, let files):
                    TryAgainSheet(store: store, ref: ref, message: message, text: text, hadFiles: files)
                case .addFolder(let computer): AddFolderSheet(store: store, computer: computer)
                case .worktree(let computer, let folder): WorktreeSheet(store: store, computer: computer, folderID: folder)
                case .renameFolder(let computer, let folder):
                    RenameFolderSheet(store: store, computer: computer, folderID: folder)
                case .removeFolder(let computer, let folder):
                    RemoveFolderSheet(store: store, computer: computer, folderID: folder)
                case .removeComputer(let computer): RemoveComputerSheet(store: store, computer: computer)
                case .upgrade(let computer): GalopinUpgradeSheet(store: store, computer: computer)
                case .profiles(let computer): DelegateProfilesSheet(store: store, computer: computer)
                case .cloud:
                    if let context = store.pages { CloudSheet(store: store, context: context) }
                }
            }
            .environment(store)
        }
    }
}

/// A sheet's frame: a title, what it holds and its buttons.
struct CodeSheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var width: CGFloat = 480
    @ViewBuilder var content: () -> Content
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title).textFont(15, .semibold).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            content()
            HStack(spacing: 8) {
                Spacer()
                buttons()
            }
        }
        .padding(20)
        .frame(width: width)
    }
}

/// Loading, a failure with a way to try again, or the content.
struct CodeStates<Content: View>: View {
    let phase: CodePhase
    let retry: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        switch phase {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let problem):
            VStack(spacing: 10) {
                Text(verbatim: LiveMapping.words(problem)).textFont(13).foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
                Button(L("Try Again"), action: retry)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready: content()
        }
    }
}

struct CodeProblemLine: View {
    let problem: CodeProblem?

    var body: some View {
        if let problem {
            Label(LiveMapping.words(problem), systemImage: "exclamationmark.triangle")
                .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

private struct UndoSheet: View {
    let store: MacStore
    let ref: AgentRef
    let message: String
    let text: String

    var body: some View {
        let restores = store.agentSession?.ref == ref ? store.agentSession?.abilities.restoresFiles == true
            : store.agentBeside?.abilities.restoresFiles == true
        CodeSheetFrame(title: L("Undo from this message?")) {
            Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8).card(radius: Radius.sm, fill: .sunken)
            Text(restores ? L("This message and everything after it leave the conversation, and the files go back to how they were.")
                          : L("This message and everything after it leave the conversation. The files stay as they are now."))
                .textFont(12).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Undo"), role: .destructive) {
                store.agentsDo { $0.undo(message, of: ref) }
                store.code.sheet = nil
            }
        }
    }
}

/// A turn taken back and sent again. Where files go back too, which ones is said first.
private struct TryAgainSheet: View {
    let store: MacStore
    let ref: AgentRef
    let message: String
    let text: String
    let hadFiles: Bool
    @State private var files: [String]? = nil
    @State private var unsure = false

    private var session: SessionState? {
        [store.agentSession, store.agentBeside].compactMap { $0 }.first { $0.ref == ref }
    }
    private var restores: Bool { session?.abilities.restoresFiles == true }

    var body: some View {
        CodeSheetFrame(title: L("Try again from here?"), width: 480) {
            Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8).card(radius: Radius.sm, fill: .sunken)
            Text(restores
                 ? L("The session goes back to before this message, which is then sent again. The files go back too.")
                 : L("The session goes back to before this message, which is then sent again. The files stay as they are now."))
                .textFont(12).fixedSize(horizontal: false, vertical: true)
            if hadFiles {
                Text(L("The files attached to the message are not sent again.")).textFont(12)
                    .foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            }
            if restores { changed }
        } buttons: {
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Go Back and Send"), role: .destructive) {
                store.agentsDo { $0.tryAgain(message, text: text, of: ref) }
                store.code.sheet = nil
            }
            // Not before the files that change are on screen.
            .disabled(session?.busy != false || (restores && files == nil && !unsure))
        }
        .task { await read() }
    }

    @ViewBuilder private var changed: some View {
        if let files {
            if files.isEmpty {
                Text(L("No file changes are listed for these turns.")).textFont(12).foregroundStyle(Color.inkMuted)
            } else {
                Text(L("Files that change back:")).textFont(12, .medium)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files, id: \.self) { path in
                            Text(verbatim: PlainText.visible(path)).textFont(11, design: .monospaced)
                                .lineLimit(1).truncationMode(.head).help(path)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        }
        if unsure {
            Text(L("The list may not be whole.")).textFont(12).foregroundStyle(Color.warn)
        } else if files == nil {
            ProgressView().controlSize(.small).accessibilityLabel(L("Reading the changes…"))
        }
    }

    /// What the retried turn and those after it changed.
    private func read() async {
        guard restores, let client = store.pages?.client, let session else {
            unsure = store.pages == nil
            return
        }
        let asked = session.transcript.messages.filter { $0.role == .user }.map(\.id)
        guard let first = asked.firstIndex(of: message) else { unsure = true; return }
        let turns = asked[first...]
        var found = Set<String>()
        var whole = turns.count <= 12
        for turn in turns.prefix(12) {
            guard let record = try? await client.turnChanges(ref, scope: "turn", message: turn) else {
                whole = false
                continue
            }
            if record.truncated == true { whole = false }
            found.formUnion(record.files.map(\.path))
        }
        files = found.sorted()
        unsure = !whole
    }
}

private struct PermissionsSheet: View {
    let store: MacStore
    let ref: AgentRef
    @State private var model: SessionRulesModel?

    var body: some View {
        CodeSheetFrame(title: L("Permissions of this session"), width: 520) {
            if let session = [store.agentSession, store.agentBeside].compactMap({ $0 }).first(where: { $0.ref == ref }),
               let current = session.permissions {
                Picker(L("Permissions"), selection: Binding(get: { current },
                                                            set: { value in store.agentsDo { $0.setPermissions(value, of: ref) } })) {
                    ForEach(AgentPermissions.allCases, id: \.self) { Text(permissionName($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(permissionHelp(current)).textFont(11).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            if let model {
                CodeStates(phase: model.phase, retry: { Task { await model.load() } }) { list(model) }
                    .frame(height: 340)
            }
        } buttons: {
            Button(L("Done")) { store.code.sheet = nil }.keyboardShortcut(.defaultAction)
        }
        .task {
            guard let context = store.pages else { return }
            let made = SessionRulesModel(context, ref: ref)
            model = made
            await made.load()
        }
    }

    private func list(_ model: SessionRulesModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                CodeProblemLine(problem: model.problem)
                if model.reviewer?.noDecisionModel == true {
                    note(L("No reviewer model is chosen: what would be reviewed asks you."))
                } else if model.reviewer?.degraded == true {
                    note(L("The reviewer is failing: what it would answer asks you."))
                }
                heading(L("Allowed with “Always”"))
                let exceptions = model.rules?.exceptions ?? []
                if exceptions.isEmpty { note(L("Nothing yet.")) }
                ForEach(exceptions) { exception in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: PlainText.visible(exception.permission)).textFont(12, .medium)
                            Text(verbatim: exception.patterns.map { PlainText.visible($0) }.joined(separator: "\n"))
                                .textFont(11, design: .monospaced).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if exception.removable != false {
                            Button(L("Remove")) { Task { await model.remove(exception.id) } }
                                .disabled(model.removing.contains(exception.id))
                        }
                    }
                    .padding(8).card(radius: Radius.sm)
                }
                heading(L("Rules in force"))
                ForEach(Array((model.rules?.rules ?? []).enumerated()), id: \.offset) { _, rule in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: PlainText.visible(rule.permission)).textFont(12, .medium)
                            .frame(width: 110, alignment: .leading)
                        Text(verbatim: PlainText.visible(rule.pattern)).textFont(11, design: .monospaced)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(verbatim: actionWord(rule.action)).textFont(11, .medium)
                            .foregroundStyle(rule.action == "deny" ? Color.danger : .inkMuted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actionWord(_ action: String) -> String {
        switch action {
        case "allow": L("Allowed")
        case "ask": L("Asks you")
        case "deny": L("Refused")
        case "auto": L("Reviewed")
        default: action
        }
    }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
    }
    private func note(_ text: String) -> some View {
        Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct SessionConnectorsSheet: View {
    let store: MacStore
    let ref: AgentRef
    @State private var model: SessionConnectorsModel?

    var body: some View {
        CodeSheetFrame(title: L("Connectors of this session")) {
            Text(L("Which of the connectors your sessions may use this one has. Choose those on the Agents page."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let model {
                CodeStates(phase: model.phase, retry: { Task { await model.load() } }) {
                    if model.options.isEmpty {
                        Text(L("Sessions on this computer have no connectors.")).textFont(12)
                            .foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        options(model)
                    }
                }
                .frame(height: 260)
                CodeProblemLine(problem: model.problem)
            }
        } buttons: {
            Button(L("Done")) { store.code.sheet = nil }.keyboardShortcut(.defaultAction)
        }
        .task {
            guard let context = store.pages else { return }
            let made = SessionConnectorsModel(context, ref: ref)
            model = made
            await made.load()
        }
    }

    private func options(_ model: SessionConnectorsModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.options) { option in
                    Toggle(isOn: Binding(get: { model.selected.contains(option.key) },
                                         set: { on in Task { await model.set(option.key, on: on) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: option.name).textFont(13)
                            if let line = option.unavailable ?? option.summary, !line.isEmpty {
                                Text(verbatim: line).textFont(11).foregroundStyle(Color.inkMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        // The switches line up at the right.
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(model.saving || option.locked == true || option.unavailable != nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ForkSheet: View {
    let store: MacStore
    let ref: AgentRef
    let upto: String?
    @State private var model: ForkModel?

    var body: some View {
        CodeSheetFrame(title: L("Fork from here"), width: 520) {
            Text(L("A new session takes the conversation up to here and goes on from your message."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let model { form(model) }
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Cancel")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(L("Fork")) {
                Task {
                    if let made = await model?.submit() {
                        store.code.sheet = nil
                        store.openSession(made)
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(model?.ready != true)
        }
        .task {
            guard let context = store.pages,
                  let session = [store.agentSession, store.agentBeside].compactMap({ $0 }).first(where: { $0.ref == ref })
            else { return }
            let made = ForkModel(context, ref: ref, engine: session.engineID, folder: session.workspaceID,
                                 mode: session.modeID, model: session.modelID, upto: upto,
                                 canCopy: session.abilities.fork)
            model = made
            await made.load()
        }
    }

    @ViewBuilder private func form(_ model: ForkModel) -> some View {
        @Bindable var bound = model
        Form {
            Picker(L("Computer"), selection: Binding(get: { model.target.computer },
                                                     set: { id in Task { await model.choose(computer: id) } })) {
                ForEach(store.agents.computers.filter { $0.status == .online || $0.id == ref.computer }) {
                    Text(verbatim: $0.name).tag($0.id)
                }
            }
            Picker(L("Folder"), selection: Binding(get: { model.target.folder }, set: { if let id = $0 { model.choose(folder: id) } })) {
                if model.target.folder == nil { Text(L("None")).tag(String?.none) }
                ForEach(model.folders) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
            }
            if !model.modes.isEmpty {
                Picker(L("Mode"), selection: Binding(get: { model.target.mode }, set: { model.choose(mode: $0) })) {
                    ForEach(model.modes) { Text(verbatim: $0.label).tag(String?.some($0.id)) }
                }
            }
            Picker(L("Model"), selection: Binding(get: { model.target.model }, set: { model.choose(model: $0) })) {
                Text(L("The computer's default")).tag(String?.none)
                ForEach(model.models) { Text(verbatim: $0.label).tag(String?.some($0.id)) }
            }
        }
        Text(L("What should the new session do?")).textFont(12, .medium)
        TextEditor(text: $bound.prompt)
            .textFont(13).scrollContentBackground(.hidden).padding(6).frame(height: 90)
            .card(radius: Radius.sm)
            .accessibilityLabel(L("What should the new session do?"))
        Text(model.copies ? L("The session itself is copied.") : L("The conversation goes along as a transcript."))
            .textFont(11).foregroundStyle(Color.inkFaint)
        if model.loading { ProgressView().controlSize(.small) }
        CodeProblemLine(problem: model.problem)
    }
}
