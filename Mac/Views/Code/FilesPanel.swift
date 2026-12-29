import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// The files of one folder: tree, search, open files and the editor. Narrow, it shows the tree or a
/// file; with room, both.
struct FilesPanel: View {
    let store: MacStore
    let context: PageContext
    let computer: AgentComputer
    let folderID: String
    /// The session whose message box "Ask About This" writes to.
    var ref: AgentRef? = nil

    private var model: CodeFilesModel {
        let computer = computer.id, folder = folderID
        return store.code.model(context, "files/" + computer + "/" + folder) {
            CodeFilesModel($0, computer: computer, folder: folder)
        }
    }

    var body: some View {
        let model = model
        WorkspaceFilesView(store: store, model: model, abilities: computer.abilities, ref: ref)
            .id(computer.id + "/" + folderID)
            .task(id: computer.id + "/" + folderID) {
                await model.refresh()
                await model.watch()
            }
    }
}

private enum FilesSide: Equatable { case tree, search }

private struct WorkspaceFilesView: View {
    let store: MacStore
    let model: CodeFilesModel
    let abilities: ComputerAbilities
    let ref: AgentRef?
    @State private var side = FilesSide.tree
    @State private var finding = false
    @State private var closing: String?

    var body: some View {
        GeometryReader { room in
            let wide = room.size.width >= 640
            HStack(spacing: 0) {
                if wide || model.current == nil {
                    sidePane.frame(width: wide ? 260 : room.size.width)
                }
                if wide { Divider() }
                if let file = model.currentFile {
                    FileEditor(store: store, model: model, file: file, ref: ref, narrow: !wide,
                               canWrite: abilities.write, close: close)
                        .id(file.path)
                } else if wide {
                    PlaceholderView(symbol: "doc.text", title: L("No file is open"),
                                    detail: L("Choose one in the list, or press ⌘P."))
                }
            }
        }
        .sheet(isPresented: $finding) { GoToFileSheet(model: model, open: { open($0) }, close: { finding = false }) }
        .sheet(isPresented: Binding(get: { !model.clash.isEmpty }, set: { if !$0 { model.answerClash(nil) } })) {
            clashSheet
        }
        .confirmationDialog(L("Close without saving?"), isPresented: Binding(get: { closing != nil },
                                                                             set: { if !$0 { closing = nil } }),
                            presenting: closing) { path in
            Button(L("Discard Changes"), role: .destructive) { model.close(path) }
        } message: { path in
            Text(verbatim: PlainText.visible(path))
        }
        .background {
            // The shortcuts of the web interface.
            Group {
                Button("") { if abilities.search { finding = true } }.keyboardShortcut("p", modifiers: .command)
                Button("") { if abilities.search { side = .search; model.current = nil } }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    private func open(_ path: String, line: Int? = nil) {
        finding = false
        Task { await model.open(path, line: line) }
    }

    private func close(_ path: String) {
        if model.files.first(where: { $0.path == path })?.dirty == true { closing = path }
        else { model.close(path) }
    }

    private var sidePane: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if side == .tree { tree } else { SearchPane(model: model, open: { open($0, line: $1) }) }
            uploads
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard abilities.upload else { return false }
            Task { await model.upload(urls, into: "") }
            return true
        }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            if abilities.search {
                Picker(L("Show"), selection: $side) {
                    Text(L("Files")).tag(FilesSide.tree)
                    Text(L("Search")).tag(FilesSide.search)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Spacer(minLength: 4)
            if abilities.search {
                IconButton(symbol: "doc.text.magnifyingglass", label: L("Go to File (⌘P)"), size: 12) { finding = true }
            }
            if abilities.upload {
                IconButton(symbol: "square.and.arrow.up", label: L("Upload…"), size: 12) { chooseUpload(into: "") }
            }
            IconButton(symbol: "arrow.clockwise", label: L("Refresh"), size: 12) { Task { await model.refresh() } }
            Menu {
                Toggle(L("Show Hidden Files"), isOn: Binding(get: { model.showHidden }, set: { model.showHidden = $0 }))
                Toggle(L("Show Files git Ignores"), isOn: Binding(get: { model.showIgnored }, set: { model.showIgnored = $0 }))
            } label: {
                Image(systemName: "eye")
            }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("What the list shows"))
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    @ViewBuilder private var tree: some View {
        let rows = model.rows
        if let problem = model.failed[""], rows.isEmpty {
            CodeStates(phase: .failed(problem), retry: { Task { await model.refresh() } }) { EmptyView() }
        } else if model.entries[""] == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            PlaceholderView(symbol: "folder", title: L("This folder is empty"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.entry.path) { row in FileTreeRow(model: model, entry: row.entry, depth: row.depth,
                                                                        abilities: abilities, open: { open($0) },
                                                                        upload: { chooseUpload(into: $0) },
                                                                        download: download) }
                    if model.truncated.contains("") {
                        Text(L("There is more than what is listed here.")).textFont(11)
                            .foregroundStyle(Color.inkFaint).padding(8)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder private var uploads: some View {
        ForEach(model.uploads) { upload in
            Divider()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    let done = String(upload.done), total = String(upload.total)
                    Text(!upload.finished ? L("Uploading \(done) of \(total)")
                         : upload.stopped ? L("Stopped after \(done) of \(total)") : L("Uploaded \(done) of \(total)"))
                        .textFont(11)
                    if upload.tooMany {
                        let limit = String(CodeFilesModel.uploadFiles)
                        Text(L("Nothing was sent: one upload takes \(limit) files at most.")).textFont(10)
                            .foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                    } else if !upload.finished {
                        ProgressView(value: upload.fraction)
                        Text(verbatim: upload.current).textFont(10).foregroundStyle(Color.inkFaint).lineLimit(1)
                            .truncationMode(.head)
                    } else if !upload.failed.isEmpty {
                        let names = upload.failed.prefix(20)
                            .map { PlainText.visible($0.path) + " (" + reason($0.reason) + ")" }.joined(separator: "\n")
                        Text(L("Not sent: \(names)")).textFont(10).foregroundStyle(Color.danger).lineLimit(6)
                            .textSelection(.enabled).help(names)
                    }
                }
                Spacer(minLength: 0)
                if upload.finished {
                    IconButton(symbol: "xmark", label: L("Dismiss"), size: 9) { model.dismissUpload(upload.id) }
                } else {
                    IconButton(symbol: "stop.circle", label: L("Stop Uploading"), size: 11) { model.cancelUpload(upload.id) }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private func reason(_ reason: CodeUpload.Reason) -> String {
        switch reason {
        case .tooLarge: L("too large: 200 MB at most")
        case .problem(let problem): LiveMapping.words(problem)
        }
    }

    private var clashSheet: some View {
        CodeSheetFrame(title: L("A file is there already"), width: 420) {
            Text(verbatim: model.clash.joined(separator: "\n")).textFont(12, design: .monospaced)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(L("Your choice holds for every file of this upload that is there already."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Button(L("Stop Uploading")) { model.answerClash(nil) }.keyboardShortcut(.cancelAction)
            Button(L("Skip")) { model.answerClash(false) }
            Button(L("Replace"), role: .destructive) { model.answerClash(true) }
        }
    }

    private func chooseUpload(into directory: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = L("Upload")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await model.upload(urls, into: directory) }
    }

    private func download(_ entry: CodeFileEntry) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.isDirectory ? entry.name + ".zip" : entry.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if let problem = await model.download(entry, to: url) {
                store.notice = NoticeState(id: -1, text: LiveMapping.words(problem))
            }
        }
    }
}

private struct FileTreeRow: View {
    let model: CodeFilesModel
    let entry: CodeFileEntry
    let depth: Int
    let abilities: ComputerAbilities
    let open: (String) -> Void
    let upload: (String) -> Void
    let download: (CodeFileEntry) -> Void

    private var locked: Bool { entry.redacted == true }
    private var outside: Bool { entry.symlink?.escapes == true }

    var body: some View {
        let expanded = model.expanded.contains(entry.path)
        Button(action: clicked) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right").textFont(8, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).opacity(entry.isDirectory ? 1 : 0).frame(width: 10)
                Image(systemName: symbol).textFont(11).foregroundStyle(Color.inkMuted).frame(width: 14)
                Text(verbatim: PlainText.visible(entry.name)).textFont(12).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(entry.ignored == true ? Color.inkFaint : .ink)
                if locked {
                    Image(systemName: "lock").textFont(9).foregroundStyle(Color.inkFaint)
                        .help(L("Not shown: it may hold secrets.")).accessibilityLabel(L("Protected"))
                }
                if outside {
                    Image(systemName: "arrow.up.right").textFont(9).foregroundStyle(Color.warn)
                        .help(L("A link that leads out of the folder")).accessibilityLabel(L("A link that leads out of the folder"))
                }
                Spacer(minLength: 4)
                if model.loading.contains(entry.path) { ProgressView().controlSize(.mini) }
                if let badge = model.badges[entry.path] {
                    Text(verbatim: badge).textFont(10, .semibold, design: .monospaced)
                        .foregroundStyle(badge == "D" || badge == "U" ? Color.danger : badge == "?" || badge == "A" ? .ok : .warn)
                        .accessibilityLabel(L("git: \(badge)"))
                }
            }
            .padding(.leading, 6 + CGFloat(depth) * 14).padding(.trailing, 8).padding(.vertical, 3)
        }
        .buttonStyle(RowButtonStyle(selected: model.current == entry.path))
        .help(entry.path)
        .accessibilityValue(entry.isDirectory ? (expanded ? L("Expanded") : L("Collapsed")) : "")
        .contextMenu {
            if entry.isDirectory {
                if abilities.upload { Button(L("Upload Into This Folder…")) { upload(entry.path) } }
                if abilities.folderDownload && abilities.download { Button(L("Download as Zip…")) { download(entry) } }
            } else if !locked && abilities.download {
                Button(L("Download…")) { download(entry) }
            }
            Button(L("Copy Path")) { copyToPasteboard(entry.path) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard abilities.upload, entry.isDirectory else { return false }
            Task { await model.upload(urls, into: entry.path) }
            return true
        }
    }

    private var symbol: String {
        if entry.isDirectory { return "folder" }
        return entry.type == "symlink" ? "link" : "doc.text"
    }

    private func clicked() {
        if entry.isDirectory { Task { await model.toggle(entry) } }
        else if !locked && !outside { open(entry.path) }
    }
}

private struct SearchPane: View {
    let model: CodeFilesModel
    let open: (String, Int) -> Void
    @State private var words = ""
    @State private var glob = ""
    @State private var regex = false
    @State private var capitals = false

    var body: some View {
        VStack(spacing: 6) {
            TextField(L("Search in files"), text: $words).textFieldStyle(.roundedBorder).onSubmit(run)
            HStack(spacing: 8) {
                Toggle(L("Match Case"), isOn: $capitals)
                Toggle(L("Regular Expression"), isOn: $regex)
            }
            .toggleStyle(.checkbox).textFont(11)
            TextField(L("Which files, for example *.swift"), text: $glob).textFieldStyle(.roundedBorder).onSubmit(run)
            results
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func run() {
        Task { await model.search(words, inNames: false, glob: glob, regex: regex, caseSensitive: capitals) }
    }

    @ViewBuilder private var results: some View {
        if model.searching {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem = model.searchProblem {
            CodeProblemLine(problem: problem)
        } else if model.matches.isEmpty {
            Text(words.isEmpty ? L("Press Return to search.") : L("Nothing found.")).textFont(12)
                .foregroundStyle(Color.inkFaint).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(model.matches.enumerated()), id: \.offset) { _, match in
                        Button { open(match.path, match.line) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: PlainText.visible(match.path) + ":" + String(match.line)).textFont(11)
                                    .foregroundStyle(Color.inkMuted).lineLimit(1).truncationMode(.head)
                                Text(verbatim: PlainText.visible(match.text)).textFont(11, design: .monospaced).lineLimit(2)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                        }
                        .buttonStyle(RowButtonStyle(selected: false))
                    }
                    if model.searchTruncated {
                        Text(L("There is more than what is listed here.")).textFont(11).foregroundStyle(Color.inkFaint)
                    }
                }
            }
        }
    }
}

private struct GoToFileSheet: View {
    let model: CodeFilesModel
    let open: (String) -> Void
    let close: () -> Void

    var body: some View {
        SearchChooser(placeholder: L("Go to a file"), nothing: L("Nothing found."), rows: { _ in
            model.names.map { path in
                ChooserRow(id: path, title: String(path.split(separator: "/").last ?? ""), detail: path, symbol: "doc.text")
            }
        }, choose: { open($0.id) }, cancel: close, typed: { words in
            Task { await model.search(words, inNames: true) }
        })
    }
}

private struct FileEditor: View {
    let store: MacStore
    let model: CodeFilesModel
    let file: CodeOpenFile
    let ref: AgentRef?
    let narrow: Bool
    let canWrite: Bool
    let close: (String) -> Void
    @State private var selection: CodeSelection?
    @State private var comparing = false
    @State private var goingTo = false
    @State private var lineText = ""
    @State private var goTo: (line: Int, count: Int)?

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Divider()
            bar
            if file.conflicted { conflict }
            if let problem = file.problem {
                CodeProblemLine(problem: problem).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if let line = file.line { goTo = (line, (goTo?.count ?? 0) + 1) } }
        .onChange(of: file.line) { _, line in if let line { goTo = (line, (goTo?.count ?? 0) + 1) } }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            if narrow { IconButton(symbol: "chevron.left", label: L("Back to the list"), size: 11) { model.current = nil } }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.files) { open in
                        HStack(spacing: 4) {
                            Button { model.current = open.path } label: {
                                Text(verbatim: PlainText.visible(open.name)).textFont(12, open.path == file.path ? .medium : .regular)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain).help(open.path)
                            if open.dirty {
                                Circle().fill(Color.brandSolid).frame(width: 6, height: 6).accessibilityLabel(L("Unsaved"))
                            }
                            Button { close(open.path) } label: { Image(systemName: "xmark").textFont(8, .semibold) }
                                .buttonStyle(.plain).foregroundStyle(Color.inkFaint)
                                .accessibilityLabel(L("Close \(open.name)"))
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(open.path == file.path ? Color.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(.vertical, 4)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Text(verbatim: PlainText.visible(file.path)).textFont(11).foregroundStyle(Color.inkFaint)
                .lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer(minLength: 4)
            if let ref, let selection {
                Button(L("Ask About This")) {
                    store.ask(about: DiffHunks.quote(path: file.path, from: selection.from, to: selection.to,
                                                     text: selection.text), in: ref)
                }
                .buttonStyle(AppButtonStyle()).fixedSize()
            }
            if file.kind == .text {
                IconButton(symbol: "number", label: L("Go to Line…"), size: 11) { goingTo = true }
                    .popover(isPresented: $goingTo) {
                        TextField(L("Line number"), text: $lineText).textFieldStyle(.roundedBorder).frame(width: 140).padding(10)
                            .onSubmit {
                                if let line = Int(lineText.trimmingCharacters(in: .whitespaces)), line > 0 {
                                    goTo = (line, (goTo?.count ?? 0) + 1)
                                }
                                goingTo = false
                            }
                    }
            }
            if file.dirty {
                Button(L("Compare")) { comparing.toggle() }.buttonStyle(AppButtonStyle()).fixedSize()
                Button(L("Discard")) { model.discard(file.path) }.buttonStyle(AppButtonStyle()).fixedSize()
            }
            if file.editable && canWrite {
                if file.saving { ProgressView().controlSize(.small) }
                Button(L("Save")) { Task { await model.save(file.path) } }
                    .buttonStyle(AppButtonStyle(kind: .primary)).fixedSize()
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!file.dirty || file.saving || file.conflicted)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    private var conflict: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("This file changed on the computer while you were editing it.")).textFont(12)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L("Compare")) { comparing.toggle() }
                Button(L("Load Theirs")) { Task { await model.takeTheirs(file.path) } }
                Button(L("Overwrite With Mine"), role: .destructive) { Task { await model.save(file.path, overwrite: true) } }
                    .disabled(file.saving)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.warn.opacity(0.12))
    }

    @ViewBuilder private var content: some View {
        switch file.kind {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let problem):
            CodeStates(phase: .failed(problem), retry: { Task { await model.read(file.path) } }) { EmptyView() }
        case .image:
            if let data = file.image, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(file.name)
            } else {
                PlaceholderView(symbol: "photo", title: L("This picture can't be shown"))
            }
        case .other:
            PlaceholderView(symbol: "doc", title: L("No preview"),
                            detail: L("Download it to open it on this Mac."))
        case .text:
            if comparing, file.dirty || file.theirs != nil {
                compare
            } else {
                VStack(spacing: 0) {
                    CodeTextView(text: file.draft ?? file.text, language: (file.name as NSString).pathExtension.lowercased(),
                                 edit: file.editable && canWrite ? { model.type(file.path, $0) } : nil,
                                 selected: { selection = $0 }, goTo: goTo)
                    if !file.whole {
                        HStack(spacing: 8) {
                            Text(L("Only the first part is shown. A file this long can't be edited here."))
                                .textFont(11).foregroundStyle(Color.inkMuted)
                            Button(L("Show More")) { Task { await model.readMore(file.path) } }.buttonStyle(AppButtonStyle())
                        }
                        .padding(6)
                    }
                }
            }
        }
    }

    /// What is saved, or what is there now after a conflict, against what was typed.
    private var compare: some View {
        let hunks = DiffHunks.hunks(old: file.theirs ?? file.text, new: file.draft ?? file.text)
        return VStack(spacing: 0) {
            HStack {
                Text(file.theirs != nil ? L("Theirs against yours") : L("Saved against yours")).textFont(12, .medium)
                Spacer()
                Button(L("Back to the Editor")) { comparing = false }.buttonStyle(AppButtonStyle())
            }
            .padding(8)
            if hunks.isEmpty {
                PlaceholderView(symbol: "checkmark.circle", title: L("No differences"))
            } else {
                ScrollView { DiffView(path: file.path, hunks: hunks) }
            }
        }
    }
}
