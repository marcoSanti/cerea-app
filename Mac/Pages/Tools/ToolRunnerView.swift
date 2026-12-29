import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// What extraction and transcription share: the file, the tool's own fields, the run, its text with
/// Copy, Save and Use in a Chat, and the history.
struct ToolRunnerView<Fields: View, Notes: View>: View {
    let store: MacStore
    let model: ToolRunModel
    let types: [UTType]
    let maxBytes: Int
    let dropWords: String
    let submit: String
    let resultTitle: String
    /// The endings offered for saving, the first also used in a chat.
    let endings: [String]
    /// Extraction text is Markdown, so it can be shown drawn.
    var drawable = false
    /// What the history keeps.
    let kept: String
    var defaultModel: String? = nil
    var models: [String] = []
    /// Recording with the microphone.
    var records = false
    @ViewBuilder var fields: () -> Fields
    @ViewBuilder var notes: (ToolResult) -> Notes

    @State private var dictation = Dictation()
    @State private var drawn = false
    @State private var deleting: ToolRun?

    /// Drawing very long text takes too long.
    private static var mostDrawn: Int { 60_000 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            file
            if model.source != nil { fields().disabled(model.busy) }
            buttons
            progress
            problem
            if let result = model.result { output(result) }
            history
        }
        .task(id: ObjectIdentifier(model)) { await model.history.load() }
        .confirmationDialog(L("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { run in
            Button(L("Delete"), role: .destructive) { Task { await model.delete(run) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("The file, its results and anything made from them are removed."))
        }
    }

    // MARK: The file

    @ViewBuilder private var file: some View {
        if dictation.busy {
            DictationRow(levels: dictation.levels, seconds: dictation.seconds, writing: dictation.phase == .writing,
                         asking: dictation.phase == .asking,
                         listening: L("Recording"), finish: L("Stop Recording"), working: L("Saving the recording…"),
                         cancel: { dictation.cancel() }, done: { dictation.done() })
                .padding(10).card(radius: Radius.md)
                .stopsDictation(dictation)
        } else if let source = model.source {
            HStack(spacing: 10) {
                Image(systemName: "doc").foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: source.name).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: Int64(source.size).formatted(.byteCount(style: .file)))
                        .textFont(11).foregroundStyle(Color.inkMuted)
                }
                Spacer(minLength: 8)
                Button(L("Clear")) { model.clear() }.buttonStyle(AppButtonStyle()).disabled(model.busy)
            }
            .padding(10).card(radius: Radius.md)
        } else {
            ToolFileZone(title: dropWords, types: types) { model.choose($0, maxBytes: maxBytes) }
            if records {
                Button { record() } label: { Label(L("Record…"), systemImage: "mic") }
                    .buttonStyle(AppButtonStyle())
            }
            if let text = dictation.problem {
                Label(text, systemImage: "mic.slash").textFont(12).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func record() {
        let model = model, maxBytes = maxBytes
        dictation.start { url, _ in
            // The recorder removes its own file: the tool works on a copy.
            let copy = url.deletingLastPathComponent()
                .appendingPathComponent(L("Recording") + " " + Date().formatted(.iso8601.year().month().day()) + ".m4a")
            try? FileManager.default.removeItem(at: copy)
            guard (try? FileManager.default.moveItem(at: url, to: copy)) != nil else { return }
            model.choose(copy, maxBytes: maxBytes, temporary: true)
        }
    }

    // MARK: Running

    @ViewBuilder private var buttons: some View {
        if model.source != nil {
            HStack(spacing: 8) {
                Button(model.source?.runID == nil ? submit : L("Run Again")) { model.run() }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canRun)
                if model.busy {
                    Button(L("Stop")) { model.cancel() }.buttonStyle(AppButtonStyle())
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        switch model.stage {
        case .idle: EmptyView()
        case .uploading(let fraction):
            ProgressView(value: fraction) { Text(L("Uploading")).textFont(12) }
                .frame(maxWidth: 320)
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("This can take a minute for a long file.")).textFont(12).foregroundStyle(Color.inkMuted)
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let problem = model.problem {
            Label(words(problem), systemImage: "exclamationmark.triangle")
                .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func words(_ problem: ToolRunModel.Problem) -> String {
        switch problem {
        case .tooLarge(let bytes):
            L("Files are limited to \(Int64(bytes).formatted(.byteCount(style: .binary))).")
        case .unreadable: L("The file could not be read.")
        case .folder: L("Folders can't be used. Choose one file.")
        case .noStoredResult: L("The stored result can't be read. Run it again.")
        case .tooManyRuns: L("Three runs are already going. Wait for one to finish.")
        case .server(let failure): LiveMapping.words(failure)
        }
    }

    // MARK: The result

    private func output(_ result: ToolResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: resultTitle).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(L("Copy")) { ToolClipboard.copy(result.text) }.buttonStyle(AppButtonStyle())
                if endings.count == 1 {
                    Button(L("Save…")) { save(result, endings[0]) }.buttonStyle(AppButtonStyle())
                } else {
                    Menu(L("Save As")) {
                        ForEach(endings, id: \.self) { ending in Button("." + ending) { save(result, ending) } }
                    }
                    .fixedSize()
                }
                Button(L("Use in a Chat")) { useInChat(result) }.buttonStyle(AppButtonStyle())
            }
            .disabled(result.text.isEmpty)
            VStack(alignment: .leading, spacing: 3) {
                notes(result)
                if result.cached == true { Text(L("This is the stored result: nothing was run or billed.")) }
            }
            .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            text(result)
        }
    }

    @ViewBuilder private func text(_ result: ToolResult) -> some View {
        if result.text.allSatisfy(\.isWhitespace) {
            Text(L("The result is empty.")).textFont(12).foregroundStyle(Color.inkMuted)
        } else {
            let canDraw = drawable && result.text.utf8.count <= Self.mostDrawn
            if canDraw {
                Picker(L("Show the text as"), selection: $drawn) {
                    Text(L("Text")).tag(false)
                    Text(L("Formatted")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Group {
                if drawn && canDraw {
                    ScrollView {
                        MarkdownText(text: result.text).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                } else {
                    CodeTextView(text: model.shownText, wrap: true)
                }
            }
            .frame(height: 320)
            .card(radius: Radius.sm)
            if model.textIsCut {
                Text(L("Only the beginning is shown. Copy or save to get all of it."))
                    .textFont(11).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private func save(_ result: ToolResult, _ ending: String) {
        store.actions.saveData(model.saveName(ending), Data(result.text.utf8))
    }

    /// The text goes to a new chat as a file, where the user writes what to do with it.
    private func useInChat(_ result: ToolResult) {
        let name = model.saveName(endings[0])
        store.newChat()
        store.actions.attachData(Data(result.text.utf8), name)
    }

    // MARK: Recent

    private var history: some View {
        let list = model.history
        return VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 4)
            Text(L("Recent")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            Text(verbatim: kept).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            if let failed = model.deleteFailed {
                ProblemLine(problem: failed)
            }
            switch list.phase {
            case .loading: ProgressView().controlSize(.small).padding(8)
            case .failed(let failure):
                HStack(spacing: 8) {
                    ProblemLine(problem: failure)
                    Button(L("Try Again")) { Task { await list.load() } }.buttonStyle(AppButtonStyle())
                }
            case .loaded where list.items.isEmpty:
                Text(L("Nothing here yet. Each run you make is kept here, newest first."))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            case .loaded:
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(list.items) { row($0) }
                    if list.hasMore {
                        HStack(spacing: 8) {
                            Button(L("Show More")) { Task { await list.more() } }
                                .buttonStyle(AppButtonStyle()).disabled(list.readingMore)
                            if list.readingMore { ProgressView().controlSize(.small) }
                            ProblemLine(problem: list.moreFailed)
                        }
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    private func row(_ run: ToolRun) -> some View {
        var parts = [toolWhen(run.createdAt), Int64(run.size).formatted(.byteCount(style: .file))]
        if let by = run.producedBy { parts.append(by) }
        if run.results.count > 1 { let count = run.results.count; parts.append(L("\(count) results")) }
        return HStack(spacing: 8) {
            Button { Task { await model.open(run, defaultModel: defaultModel, models: models) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: run.name).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: parts.filter { !$0.isEmpty }.joined(separator: " · "))
                        .textFont(11).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).padding(.horizontal, 10)
            }
            .buttonStyle(RowButtonStyle(selected: model.source?.runID == run.id))
            .disabled(model.busy)
            .accessibilityHint(L("Shows the result again"))
            if model.opening == run.id { ProgressView().controlSize(.small) }
            Button { deleting = run } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(Color.inkMuted)
                .help(L("Delete"))
                .accessibilityLabel(L("Delete \(run.name)"))
        }
    }
}
