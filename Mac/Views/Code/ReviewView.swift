import AppKit
import CereaCore
import SwiftUI

/// What a session or one turn changed, to keep or revert file by file and change by change.
struct ReviewView: View {
    let store: MacStore
    let context: PageContext
    let session: SessionState
    let changes: AgentChanges
    @AppStorage("diffSideBySide", store: AppDefaults.current) private var sideBySide = false
    @State private var closed: Set<String> = []
    @State private var deleting: AgentFileChange?
    @State private var width = 0.0

    private var turn: String {
        if case .turn(let message) = changes.scope { message } else { "session" }
    }

    private var model: ReviewModel {
        let ref = session.ref, folder = session.workspaceID, turn = turn
        return store.code.model(context, "review/" + ref.draftKey + "/" + turn) {
            ReviewModel($0, ref: ref, folder: folder, turn: turn)
        }
    }

    private var computer: AgentComputer? { store.agents.computer(session.ref.computer) }
    private var write: Bool { computer?.status == .online && computer?.abilities.write == true && !session.readOnly }
    private var delete: Bool { write && computer?.abilities.delete == true }
    private var split: Bool { sideBySide && width >= 720 }

    var body: some View {
        let model = model
        VStack(spacing: 0) {
            bar(model)
            if model.marksFailed {
                note(L("Your Keep and Revert marks couldn't be stored. They show only here."), symbol: "exclamationmark.triangle")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(changes.files) { file in
                        fileRow(model, file)
                        if !closed.contains(file.path) { fileBody(model, file) }
                    }
                    if changes.truncated { note(L("There is more than what is listed here."), symbol: "info.circle") }
                }
                .padding(.bottom, 12)
            }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0 }
        .task(id: changes.files) { await model.load(changes.files) }
        .confirmationDialog(L("Delete this file?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { file in
            Button(L("Delete File"), role: .destructive) { Task { await model.deleteCreated(file) } }
        } message: { file in
            Text(L("The session made \(PlainText.visible(file.path)). Reverting deletes it from the computer. This can't be undone."))
        }
    }

    private func bar(_ model: ReviewModel) -> some View {
        HStack(spacing: 8) {
            if width >= 720 {
                Picker(L("Layout"), selection: $sideBySide) {
                    Text(L("One Column")).tag(false)
                    Text(L("Side by Side")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Spacer()
            Button(L("Keep All")) { Task { await model.keepAll() } }.buttonStyle(AppButtonStyle())
                .disabled(changes.files.allSatisfy { model.state($0) != nil })
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func fileRow(_ model: ReviewModel, _ file: AgentFileChange) -> some View {
        let open = !closed.contains(file.path)
        let state = model.state(file)
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button {
                    if open { closed.insert(file.path) } else { closed.remove(file.path) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                            .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                        Text(verbatim: PlainText.visible(file.path)).textFont(12, .medium).lineLimit(1).truncationMode(.head)
                            .foregroundStyle(Color.ink)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(file.path)
                .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
                Text(verbatim: kindWord(file.kind)).textFont(10).foregroundStyle(Color.inkFaint).fixedSize()
                if let state { badge(state) }
                if model.busy == file.path {
                    ProgressView().controlSize(.mini)
                } else {
                    Menu {
                        Button(L("Keep")) { Task { await model.keep(file) } }.disabled(state == .kept || state == .reverted)
                        if model.canRevert(file, write: write, delete: delete) {
                            Button(file.kind == .added ? L("Revert (Delete File)…") : L("Revert")) {
                                if file.kind == .added { deleting = file } else { Task { await model.revert(file) } }
                            }
                            .disabled(state == .reverted || model.busy != nil)
                        }
                        Divider()
                        Button(L("Copy Path")) { copyToPasteboard(file.path) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Actions for \(PlainText.visible(file.path))"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .background(Color.surface)
    }

    @ViewBuilder private func fileBody(_ model: ReviewModel, _ file: AgentFileChange) -> some View {
        if model.conflicts.contains(file.path) {
            note(L("The file changed on the computer since this was made. Nothing was written."), symbol: "exclamationmark.triangle")
        }
        if let problem = model.problems[file.path] {
            CodeProblemLine(problem: problem).padding(.horizontal, 12).padding(.vertical, 4)
        }
        switch file.hidden {
        case .binary?: note(L("A binary file: there is no text to show."), symbol: "info.circle")
        case .large?: note(L("Too large to show."), symbol: "info.circle")
        case .protected?: note(L("Not shown: it may hold secrets."), symbol: "lock")
        case nil where !model.ready(file):
            ProgressView().controlSize(.small).padding(8)
        case nil:
            let reverted = model.reverted(file)
            let ref = session.ref
            DiffView(path: file.path, hunks: model.hunks(file), sideBySide: split,
                     ask: session.readOnly ? nil : { store.ask(about: $0, in: ref) }) { hunk in
                if reverted.contains(hunk.index) {
                    Text(L("Reverted")).textFont(11).foregroundStyle(Color.inkMuted)
                } else {
                    if model.isKept(file, hunk: hunk) {
                        Label(L("Kept"), systemImage: "checkmark").textFont(11).foregroundStyle(Color.ok)
                    } else {
                        Button(L("Keep")) { Task { await model.keep(file, hunk: hunk) } }.buttonStyle(AppButtonStyle())
                    }
                    if model.canRevert(file, write: write, delete: delete) && file.kind != .added {
                        Button(L("Revert")) { Task { await model.revert(file, hunk: hunk) } }
                            .buttonStyle(AppButtonStyle()).disabled(model.busy != nil)
                    }
                }
            }
        }
    }

    private func badge(_ state: ReviewModel.FileState) -> some View {
        let words = switch state {
        case .kept: L("Kept")
        case .reverted: L("Reverted")
        case .partly: L("Partly Reverted")
        }
        return Text(verbatim: words).textFont(10, .medium).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.sunken, in: Capsule())
    }

    private func kindWord(_ kind: AgentFileChange.Kind) -> String {
        switch kind {
        case .added: L("Added")
        case .modified: L("Changed")
        case .deleted: L("Deleted")
        }
    }
}
