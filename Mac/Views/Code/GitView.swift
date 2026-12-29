import CereaCore
import SwiftUI

/// The uncommitted changes of a folder: stage, look, commit and change branches.
struct GitView: View {
    let store: MacStore
    let context: PageContext
    let computer: AgentComputer
    let folderID: String
    /// The session whose message box "Ask About This" writes to.
    var ref: AgentRef? = nil
    @AppStorage("diffSideBySide", store: AppDefaults.current) private var sideBySide = false
    @State private var open: Set<String> = []
    @State private var width = 0.0
    @State private var branching = false
    @State private var newBranch = ""

    /// The computer's owner lets nothing be written: it is looked at only.
    private var readOnly: Bool { !computer.abilities.write }
    private var why: String { L("This computer doesn't allow changes, so nothing can be staged, committed or switched.") }

    private var model: GitModel {
        let computer = computer.id, folder = folderID
        return store.code.model(context, "git/" + computer + "/" + folder) {
            GitModel($0, computer: computer, folder: folder)
        }
    }

    private var split: Bool { sideBySide && width >= 720 }

    var body: some View {
        let model = model
        CodeStates(phase: model.phase, retry: { Task { await model.load() } }) {
            VStack(spacing: 0) {
                bar(model)
                Divider()
                if readOnly {
                    Text(verbatim: why).textFont(11).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 4)
                }
                if let problem = model.problem { failure(problem) }
                list(model)
                Divider()
                // A view of its own: typing the message redraws only it.
                CommitBox(model: model, readOnly: readOnly, why: why)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0 }
        .task(id: computer.id + "/" + folderID) { await model.load() }
    }

    private func bar(_ model: GitModel) -> some View {
        HStack(spacing: 8) {
            Menu {
                if let branches = model.branches {
                    ForEach(branches.branches) { branch in
                        Toggle(PlainText.visible(branch.name), isOn: Binding(get: { branch.current == true }, set: { on in
                            if on { Task { await model.branch(branch.name, create: false) } }
                        }))
                    }
                    Divider()
                }
                Button(L("New Branch…")) { branching = true }
            } label: {
                Label(PlainText.visible(model.state?.branch ?? L("No branch")), systemImage: "arrow.triangle.branch")
            }
            .menuStyle(.button).fixedSize().disabled(model.busy || readOnly).help(readOnly ? why : "")
            .accessibilityLabel(L("Branch: \(model.state?.branch ?? L("No branch"))"))
            .popover(isPresented: $branching) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("New branch from what is checked out")).textFont(12)
                    TextField(L("Name"), text: $newBranch).textFieldStyle(.roundedBorder)
                        .onSubmit { create(model) }
                    HStack {
                        Spacer()
                        Button(L("Create and Switch")) { create(model) }
                            .disabled(newBranch.allSatisfy(\.isWhitespace))
                    }
                }
                .padding(12).frame(width: 260)
            }
            if model.busy { ProgressView().controlSize(.small) }
            Spacer()
            if width >= 720 {
                Picker(L("Layout"), selection: $sideBySide) {
                    Text(L("One Column")).tag(false)
                    Text(L("Side by Side")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            IconButton(symbol: "arrow.clockwise", label: L("Refresh"), size: 12) {
                Task { await model.load(); await model.loadBranches() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .task { await model.loadBranches() }
    }

    private func create(_ model: GitModel) {
        let name = newBranch
        Task {
            if await model.branch(name, create: true) {
                newBranch = ""
                branching = false
            }
        }
    }

    @ViewBuilder private func failure(_ problem: CodeProblem) -> some View {
        if case .commitFailed(let output, let timedOut) = problem {
            VStack(alignment: .leading, spacing: 4) {
                Text(timedOut ? L("The commit took too long and was stopped.") : L("The commit was refused. What the hooks printed:"))
                    .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                if !output.isEmpty {
                    ScrollView {
                        Text(verbatim: PlainText.visible(output)).textFont(11, design: .monospaced).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                }
            }
            .padding(10)
        } else {
            CodeProblemLine(problem: problem).padding(10)
        }
    }

    @ViewBuilder private func list(_ model: GitModel) -> some View {
        if model.staged.isEmpty && model.unstaged.isEmpty {
            PlaceholderView(symbol: "checkmark.circle", title: L("Nothing to commit"),
                            detail: model.committed.map { L("Committed: \(PlainText.visible($0.summary ?? $0.commit ?? ""))") })
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    section(model, L("Staged"), model.staged, staged: true)
                    section(model, L("Not Staged"), model.unstaged, staged: false)
                    if model.state?.truncated == true {
                        Text(L("There is more than what is listed here.")).textFont(11)
                            .foregroundStyle(Color.inkFaint).padding(8)
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder private func section(_ model: GitModel, _ title: String, _ changes: [CodeGitState.Change], staged: Bool) -> some View {
        if !changes.isEmpty {
            HStack {
                Text(verbatim: title + " (" + String(changes.count) + ")").textFont(11, .semibold)
                    .foregroundStyle(Color.inkMuted).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(staged ? L("Unstage All") : L("Stage All")) { Task { await model.stage(changes, staged: !staged) } }
                    .buttonStyle(AppButtonStyle()).disabled(model.busy || readOnly).help(readOnly ? why : "")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ForEach(changes) { change in
                row(model, change, staged: staged)
                if open.contains(GitModel.diffKey(change.path, staged: staged)) { diff(model, change, staged: staged) }
            }
        }
    }

    private func row(_ model: GitModel, _ change: CodeGitState.Change, staged: Bool) -> some View {
        let key = GitModel.diffKey(change.path, staged: staged)
        let conflicted = change.conflicted == true
        let letter = conflicted ? "U" : CodeGitState.letter(staged ? change.staged : change.unstaged)
        let name = change.origPath.map { PlainText.visible($0) + " → " + PlainText.visible(change.path) }
            ?? PlainText.visible(change.path)
        return HStack(spacing: 8) {
            Button {
                if open.contains(key) { open.remove(key) }
                else { open.insert(key); Task { await model.diff(change.path, staged: staged) } }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                        .rotationEffect(.degrees(open.contains(key) ? 90 : 0)).frame(width: 10)
                    Text(verbatim: letter).textFont(11, .semibold, design: .monospaced)
                        .foregroundStyle(conflicted || letter == "D" ? Color.danger : .warn).frame(width: 12)
                        .accessibilityLabel(word(conflicted ? nil : staged ? change.staged : change.unstaged))
                    Text(verbatim: name).textFont(12).lineLimit(1).truncationMode(.head)
                    if conflicted { Text(L("Conflict")).textFont(10).foregroundStyle(Color.danger) }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(change.path)
            .accessibilityValue(open.contains(key) ? L("Expanded") : L("Collapsed"))
            Button(staged ? L("Unstage") : L("Stage")) { Task { await model.stage([change], staged: !staged) } }
                .buttonStyle(AppButtonStyle()).disabled(model.busy || readOnly).help(readOnly ? why : "")
        }
        .padding(.horizontal, 12).padding(.vertical, 3)
        .contextMenu { Button(L("Copy Path")) { copyToPasteboard(change.path) } }
    }

    @ViewBuilder private func diff(_ model: GitModel, _ change: CodeGitState.Change, staged: Bool) -> some View {
        switch model.diffs[GitModel.diffKey(change.path, staged: staged)] {
        case nil:
            ProgressView().controlSize(.small).padding(8)
                .task { await model.diff(change.path, staged: staged) }
        case .failure(let problem):
            CodeProblemLine(problem: problem).padding(.horizontal, 12).padding(.vertical, 4)
        case .success(let found):
            if found.binary == true {
                words(L("A binary file: there is no text to show."))
            } else if found.large == true {
                words(L("Too large to show."))
            } else if found.before == nil && found.after == nil {
                words(found.reason.map { PlainText.visible($0) } ?? L("Not shown: it may hold secrets."))
            } else {
                let hunks = model.hunks[GitModel.diffKey(change.path, staged: staged)] ?? []
                if hunks.isEmpty {
                    words(L("No differences"))
                } else {
                    let ref = ref
                    DiffView(path: change.path, hunks: hunks, sideBySide: split,
                             ask: ref.map { ref in { store.ask(about: $0, in: ref) } })
                }
            }
        }
    }

    private func word(_ change: String?) -> String {
        switch change {
        case "added": L("Added")
        case "modified": L("Modified")
        case "deleted": L("Deleted")
        case "renamed": L("Renamed")
        case "copied": L("Copied")
        case "type_changed": L("Type changed")
        case "untracked": L("Untracked")
        case nil: L("Conflict")
        default: L("Modified")
        }
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
    }

}

private struct CommitBox: View {
    let model: GitModel
    let readOnly: Bool
    let why: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(L("Commit message"), text: Binding(get: { model.message }, set: { model.message = $0 }), axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.roundedBorder)
            HStack {
                if let made = model.committed {
                    Text(L("Committed: \(PlainText.visible(made.summary ?? made.commit ?? ""))")).textFont(11)
                        .foregroundStyle(Color.inkMuted).lineLimit(2)
                }
                Spacer()
                Button(L("Commit")) { Task { await model.commit() } }
                    .buttonStyle(AppButtonStyle(kind: .primary)).disabled(!model.canCommit || readOnly)
                    .help(readOnly ? why : "")
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(10)
    }
}
