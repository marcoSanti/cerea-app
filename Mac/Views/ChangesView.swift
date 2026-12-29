import CereaCore
import SwiftUI

/// What the session changed, file by file, read only. The files and their lines are one lazy list.
struct ChangesView: View {
    @Bindable var store: MacStore
    let changes: AgentChanges
    @Environment(\.textScale) private var scale

    private var place: String {
        let which = switch changes.scope {
        case .session: "/s/"
        case .uncommitted: "/u/"
        case .turn(let message): "/t/" + message + "/"
        }
        return "diff/" + (store.openHead?.ref.draftKey ?? "") + which
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Changes")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            Picker(L("Which changes"), selection: Binding(get: { changes.scope },
                                                          set: { store.agentsActions?.showChanges($0) })) {
                if case .turn = changes.scope { Text(L("Turn")).tag(changes.scope) }
                Text(L("Session")).tag(AgentChanges.Scope.session)
                Text(L("Uncommitted")).tag(AgentChanges.Scope.uncommitted)
            }
            .pickerStyle(.segmented).labelsHidden()
            if changes.phase == .ready && !changes.files.isEmpty {
                let files = String(changes.files.count)
                HStack(spacing: 8) {
                    Text(L("Files: \(files)")).foregroundStyle(Color.inkFaint)
                    Counts(added: changes.files.reduce(0) { $0 + $1.added },
                           removed: changes.files.reduce(0) { $0 + $1.removed })
                }
                .textFont(11)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        switch changes.phase {
        case .loading:
            ProgressView(L("Loading the changes…")).controlSize(.small).textFont(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            PlaceholderView(symbol: "exclamationmark.triangle", title: L("The changes couldn't be loaded"),
                            button: L("Try Again")) { store.agentsActions?.showChanges(changes.scope) }
        case .ready:
            if let git { git }
            else if let context = store.pages, let session = store.session(in: .window), changes.scope != .uncommitted,
                    !changes.files.isEmpty {
                VStack(spacing: 0) {
                    if changes.wider {
                        note(L("The computer couldn't tell what this session changed: these are the folder's uncommitted changes."))
                    }
                    ReviewView(store: store, context: context, session: session, changes: changes)
                        .id(session.ref.draftKey)
                }
            } else {
            VStack(spacing: 0) {
                if changes.wider {
                    note(L("The computer couldn't tell what this session changed: these are the folder's uncommitted changes."))
                }
                if changes.files.isEmpty {
                    PlaceholderView(symbol: "checkmark.circle", title: L("No changes"))
                } else {
                    list
                }
            }
            }
        }
    }

    /// The uncommitted changes with staging and commit, where the computer and the folder have git.
    private var git: GitView? {
        guard changes.scope == .uncommitted, let context = store.pages, let session = store.session(in: .window),
              !session.readOnly, let computer = store.agents.computer(session.ref.computer), computer.abilities.git,
              computer.folders.first(where: { $0.id == session.workspaceID })?.isGitRepo == true else { return nil }
        return GitView(store: store, context: context, computer: computer, folderID: session.workspaceID, ref: session.ref)
    }

    private var list: some View {
        let opened = DiffRows.startsOpen(changes.files)
        let prefix = place
        let folds = store.folds
        let rows = DiffRows.make(changes.files) { folds[prefix + $0, otherwise: opened.contains($0)] }
        // One width for the numbers of every file.
        let number = (CGFloat(DiffRows.digits(changes.files)) * 7 * scale + 6).rounded()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    switch row {
                    case .file(let file, let open):
                        FileRow(file: file, open: open) { store.folds[prefix + file.path, otherwise: false] = !open }
                    case .hidden(_, let why): note(hiddenWords(why))
                    case .gap:
                        Text(verbatim: "⋯").textFont(11).foregroundStyle(Color.inkFaint)
                            .frame(maxWidth: .infinity).padding(.vertical, 1).background(Color.sunken)
                            .accessibilityHidden(true)
                    case .line(let path, _, _, let line): LineRow(line: line, path: path, number: number)
                    }
                }
                if changes.truncated { note(L("There is more than what is listed here.")) }
            }
            .padding(.bottom, 12)
        }
        // Code reads left to right whatever the text around it does.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func hiddenWords(_ why: AgentFileChange.Hidden) -> String {
        switch why {
        case .binary: L("A binary file: there is no text to show.")
        case .large: L("Too large to show.")
        case .protected: L("Not shown: it may hold secrets.")
        }
    }
}

private struct Counts: View {
    let added: Int
    let removed: Int
    var body: some View {
        let plus = String(added), minus = String(removed)
        HStack(spacing: 6) {
            Text(verbatim: "+" + plus).foregroundStyle(Color.ok)
            Text(verbatim: "−" + minus).foregroundStyle(Color.danger)
        }
        .monospacedDigit().fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Lines added: \(plus), removed: \(minus)"))
    }
}

private struct FileRow: View {
    let file: AgentFileChange
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                    Image(systemName: symbol).textFont(12).foregroundStyle(Color.inkMuted)
                        .help(kindWord).accessibilityLabel(kindWord)
                    Text(verbatim: PlainText.visible(file.path)).textFont(12, .medium).lineLimit(1).truncationMode(.head)
                        .foregroundStyle(Color.ink)
                    Spacer(minLength: 4)
                    Counts(added: file.added, removed: file.removed).textFont(11)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(file.path)
            .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
        }
        .background(Color.surface)
        .contextMenu { Button(L("Copy Path")) { copyToPasteboard(file.path) } }
    }

    private var symbol: String {
        switch file.kind {
        case .added: "doc.badge.plus"
        case .modified: "doc.text"
        case .deleted: "doc.badge.ellipsis"
        }
    }

    private var kindWord: String {
        switch file.kind {
        case .added: L("Added file")
        case .modified: L("Changed file")
        case .deleted: L("Deleted file")
        }
    }
}

private struct LineRow: View {
    let line: AgentHunk.Line
    let path: String
    let number: CGFloat

    var body: some View {
        let shown = DiffRows.shown(line.text)
        HStack(alignment: .top, spacing: 0) {
            Text(verbatim: line.old.map { String($0) } ?? "").frame(width: number, alignment: .trailing)
            Text(verbatim: line.new.map { String($0) } ?? "").frame(width: number, alignment: .trailing)
            Text(verbatim: line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").frame(width: 16)
            // Colour only for lines of a usual length.
            Text(shown.utf16.count <= 400 ? highlightedCode(shown, language: DiffRows.language(path)) : AttributedString(shown))
                .foregroundStyle(Color.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textFont(11, design: .monospaced)
        .foregroundStyle(Color.inkFaint)
        .padding(.vertical, 1).padding(.trailing, 8)
        .background(line.kind == .added ? Color.ok.opacity(0.13) : line.kind == .removed ? Color.danger.opacity(0.12) : .clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(shown))
    }

    private func spoken(_ text: String) -> String {
        let at = String(line.new ?? line.old ?? 0)
        return switch line.kind {
        case .added: L("Added, line \(at): \(text)")
        case .removed: L("Removed, line \(at): \(text)")
        case .same: L("Line \(at): \(text)")
        }
    }
}
