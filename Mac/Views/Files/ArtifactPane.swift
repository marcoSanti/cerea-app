import AppKit
import CereaCore
import SwiftUI
import WebKit

/// One artifact in the panel: its controls, then what it holds.
struct ArtifactPane: View {
    let store: MacStore
    let artifact: Artifact
    /// Nil follows the latest.
    let chosen: ArtifactPick?
    @State private var source = false
    /// What changed since `against`, or since the version before, in place of the version.
    @State private var changes = false
    @State private var against: ArtifactPick? = nil
    @State private var page = SealedPageHandle()
    /// The errors of the page on screen.
    @State private var problems = PageProblems()
    /// The problems as they were when "Fix This…" was pressed: what is shown is what is sent.
    @State private var fixing: FixRequest? = nil

    private struct FixRequest: Identifiable {
        let id = UUID()
        let problems: PageProblems
    }
    /// The picture of the page that is being marked.
    @State private var marking: PagePicture? = nil
    @State private var capturing = false
    @AppStorage("codeWrap", store: AppDefaults.current) private var wrap = false
    /// The version whose whole text did not come.
    @State private var unread: ArtifactWholeKey? = nil
    @State private var tries = 0

    private var version: ArtifactVersion { artifact.shown(chosen) }
    private var count: Int { artifact.versions.count }
    private var linked: Bool { !artifact.identifier.isEmpty }
    /// There is no text of this version to hand out: it was deleted, or builds on one that was.
    private var textless: Bool { version.deleted || version.partial }
    /// The newest version's whole text to ask the server for, also for the editor.
    private var wanted: ArtifactWholeKey? {
        linked && (editor != nil || version.number == count) ? store.transcript.items.wholeKey(artifact.identifier) : nil
    }
    /// Another chat, a newer version or "Try Again" asks again.
    private var request: String {
        wanted.map { "\(store.transcript.chat ?? "")/\($0.number)/\($0.messageID)/\(tries)" } ?? ""
    }
    private var editor: DocumentEditor? {
        store.editor.flatMap { $0.identifier == artifact.identifier ? $0 : nil }
    }

    /// Markdown, tables and pages have a preview and their source; code is only source.
    private var hasPreview: Bool { version.type != .code }
    /// A component or a deck is drawn once it is whole; pages, drawings and diagrams as they grow.
    private var waiting: Bool { !version.complete && version.type.isDrawn && !LivePreview.isLive(version.type) }
    private var showsSource: Bool { source || waiting || version.type == .code }

    /// The versions this one can be compared with: the earlier ones that have their text.
    private var earlier: [ArtifactVersion] { artifact.versions.filter { $0.number < version.number && !$0.deleted && !$0.partial } }
    private var compared: ArtifactVersion? { earlier.first { $0.pick == against } ?? earlier.last }
    private var comparable: Bool { version.complete && !textless && compared != nil }

    private func author(_ version: ArtifactVersion) -> String {
        !version.byUser ? L("The assistant") : version.beforeAssistant ? L("Before the assistant's changes") : L("Your edits")
    }

    private var codeLanguage: String {
        switch version.type {
        case .code: version.language ?? ""
        case .html, .svg: "html"
        case .react: "jsx"
        case .markdown: "markdown"
        case .slides: isHTMLDeck(version.content) ? "html" : "markdown"
        case .mermaid, .table: ""
        }
    }

    private var fileName: String {
        artifactFileName(identifier: linked ? artifact.identifier : version.title, kind: version.type,
                         language: version.language, content: version.content)
    }

    private var editable: Bool {
        linked && chosen == nil && store.documentCalls && store.transcript.chat != nil
            && store.transcript.items.editable(artifact.identifier) != nil
    }

    /// A link names a version by the number the server counts, over every branch of the chat.
    private var linkable: Bool {
        linked && store.canShareLinks && store.transcript.chat != nil && !textless && version.complete
            && store.transcript.items.numbersMatch(artifact.identifier)
    }

    /// A drawn page or deck, as it is on screen.
    private var presentable: Bool {
        version.complete && !textless && !showsSource && !(changes && comparable) && version.type.isDrawn
    }

    private func present(on screen: NSScreen?) {
        let kind = version.type, content = version.content, title = version.title, view = page.view
        Task {
            let at = kind == .slides ? await view?.slide() : nil
            Presentation.start(store: store, kind: kind, content: content, title: title, on: screen, slide: at)
        }
    }

    private func told(_ found: PageProblems) {
        #if DEBUG
        if store.sampleProblems != nil { return }
        #endif
        problems = found
    }

    #if DEBUG
    private func showSample() {
        if let sample = store.sampleProblems { problems = sample }
        guard store.sampleMarking, let data = Samples.picture(.systemTeal, .systemIndigo),
              let picture = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        marking = PagePicture(image: picture, fileName: "offsite-v1-screenshot.png", subject: "\"Offsite\" (v1)", sample: true)
    }
    #endif

    /// A picture of the part of the page that is on screen.
    private func annotate() {
        let content = version.content, before = page.onScreen
        guard !capturing, let web = page.view?.webView,
              PageOnScreen.pictureShows(content, before: before, after: before) else {
            store.hint = L("Could not take the picture: the preview is not ready.")
            return
        }
        capturing = true
        // Named now: a new version can arrive while the picture is taken.
        let identifier = linked ? artifact.identifier : version.title, number = version.number, title = version.title
        web.takeSnapshot(with: nil) { image, _ in
            MainActor.assumeIsolated {
                capturing = false
                // The same view held this version before the picture was taken and after.
                guard PageOnScreen.pictureShows(content, before: before, after: page.onScreen),
                      let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    store.hint = L("Could not take the picture: the preview changed.")
                    return
                }
                marking = PagePicture(image: picture, fileName: ImageMarks.fileName(identifier: identifier, version: number),
                                      subject: "\"\(title)\" (v\(number))")
            }
        }
    }

    private func shareLink() {
        guard let chat = store.transcript.chat else { return }
        let target = ShareTarget(.artifact(conversation: chat, identifier: artifact.identifier,
                                           version: version.number, latest: count, message: version.countedFrom,
                                           latestMessage: artifact.latest.countedFrom), title: version.title)
        store.shareLink(target, subtitle: L("\(version.type.label), version \(version.number)"), excerpt: version.content)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let editor {
                EditPane(store: store, editor: editor, latest: artifact.latest).id(ObjectIdentifier(editor))
            } else {
                controls
                bars
                Divider()
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $marking) { picture in
            MarkPictureSheet(picture: picture) { result in
                marking = nil
                if let result { store.attachMarked(result.0, name: picture.fileName, notes: result.1) }
            }
        }
        #if DEBUG
        .onAppear { showSample() }
        #endif
        .task(id: request) { await readWhole() }
        .onChange(of: version.number) { _, _ in problems = PageProblems() }
        .onChange(of: version.content) { _, _ in problems = PageProblems() }
        .sheet(item: $fixing) { request in
            PageProblemsSheet(problems: request.problems, waiting: store.composer.streaming, can: store.canSendFix) { send in
                fixing = nil
                if send { store.sendFix(request.problems) }
            }
        }
    }

    private var controls: some View {
        Flow(spacing: 8) {
            if hasPreview {
                Picker(L("View"), selection: $source) {
                    Text(L("Preview")).tag(false)
                    Text(L("Source")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(waiting || textless)
            }
            if count > 1 {
                HStack(spacing: 2) {
                    IconButton(symbol: "chevron.left", label: L("Earlier Version"), size: 10) { show(version.number - 1) }
                        .disabled(version.number <= 1)
                    Menu {
                        ForEach(artifact.versions.reversed(), id: \.number) { each in
                            Button(L("Version \(String(each.number)): \(author(each))")) { show(each.number) }
                        }
                    } label: {
                        Text(L("Version \(version.number) of \(count)")).textFont(11).foregroundStyle(Color.inkMuted)
                            .monospacedDigit()
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    IconButton(symbol: "chevron.right", label: L("Later Version"), size: 10) { show(version.number + 1) }
                        .disabled(version.number >= count)
                    if version.number < count {
                        Button(L("Latest")) { show(count) }.controlSize(.small).padding(.leading, 4)
                    }
                    Text(verbatim: author(version)).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                        .fixedSize().padding(.leading, 6)
                }
            }
            if comparable {
                Toggle(L("Changes"), isOn: $changes).toggleStyle(.button).controlSize(.small)
                    .help(L("Show what changed"))
                if changes, earlier.count > 1, let compared {
                    Menu(L("Since version \(String(compared.number))")) {
                        ForEach(earlier.reversed(), id: \.number) { each in
                            Button(L("Version \(String(each.number)): \(author(each))")) { against = each.pick }
                        }
                    }
                    .controlSize(.small).fixedSize()
                }
            }
            HStack(spacing: 2) {
                if showsSource {
                    IconButton(symbol: wrap ? "arrow.turn.down.left" : "arrow.left.and.right",
                               label: wrap ? L("Don't Wrap Lines") : L("Wrap Lines"), size: 11) { wrap.toggle() }
                }
                IconButton(symbol: "doc.on.doc", label: L("Copy"), size: 11) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(version.content, forType: .string)
                }
                .disabled(textless)
                IconButton(symbol: "arrow.down.circle", label: L("Save to This Mac…"), size: 12) {
                    store.actions.saveData(fileName, Data(version.content.utf8))
                }
                .disabled(textless || !version.complete)
                ShareButton { store.actions.copyData(fileName, Data(version.content.utf8)) }
                    .frame(width: 26, height: 24)
                    .disabled(textless || !version.complete)
                if linkable {
                    IconButton(symbol: "link", label: L("Share Link…"), size: 12) { shareLink() }
                }
                if linked, !textless, version.complete {
                    ExportMenu(store: store, artifact: artifact, version: version)
                }
                if presentable && version.type != .slides && store.takesPictures {
                    Button(L("Annotate")) { annotate() }.controlSize(.small).disabled(capturing)
                        .help(L("Take a picture of the preview, mark it up and add it to the chat"))
                        .padding(.leading, 4)
                }
                if presentable {
                    PresentButton(slides: version.type == .slides) { screen in present(on: screen) }
                }
                if editable {
                    Button(L("Edit")) { store.startEditing(artifact.identifier) }.controlSize(.small).padding(.leading, 4)
                        .onAppear { if version.type == .markdown { warmEditor() } }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var bars: some View {
        if version.number < count {
            PanelNote(text: L("This is an earlier version."), symbol: "clock.arrow.circlepath") {
                Button(L("Open the Current Version")) { show(count) }.controlSize(.small)
            }
        }
        if version.byUser && count == 1 { PanelNote(text: L("This version has your edits."), symbol: "pencil") }
        if linked && chosen == nil && store.documentCalls && store.transcript.items.heldElsewhere(artifact.identifier) {
            PanelNote(text: L("Another version of this chat has this file too, so it can't be edited here. You can copy its text."),
                      symbol: "pencil.slash")
        }
        if version.failedPairs > 0 {
            PanelNote(text: L("\(version.failedPairs) changes did not match and were left out."), symbol: "exclamationmark.triangle")
        }
        if version.interrupted {
            PanelNote(text: L("The reply ended before this was finished."), symbol: "exclamationmark.triangle")
        }
        if !version.complete { PanelNote(text: L("Writing…"), symbol: "ellipsis") }
        if version.complete && !textless && !problems.isEmpty {
            PanelNote(text: problems.count == 1 ? L("The page reported 1 problem.") : L("The page reported \(problems.count) problems."),
                      symbol: "exclamationmark.triangle") {
                Button(L("Fix This…")) { fixing = FixRequest(problems: problems) }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if version.deleted {
            PanelMessage(text: L("This version was deleted."), symbol: "trash")
        } else if version.partial {
            missingText
        } else if version.content.isEmpty {
            PanelMessage(text: version.complete ? L("There is nothing in it.") : L("Writing…"), symbol: version.type.symbol)
        } else if changes, comparable, let compared {
            VersionDiffView(old: compared.content, new: version.content, byWord: version.type == .markdown)
                .id("\(compared.number)/\(version.number)")
        } else if showsSource {
            CodeTextView(text: version.content, language: codeLanguage, wrap: wrap, following: !version.complete)
        } else {
            switch version.type {
            case .markdown:
                DocumentPreview(store: store, markdown: version.content, streaming: !version.complete)
            case .table: TableGrid(csv: version.content)
            default:
                SealedArtifactPane(store: store, kind: version.type, content: version.content, complete: version.complete,
                                   handle: page, problems: { told($0) })
                    // Another version is another page; one that grows keeps its place.
                    .id(LivePreview.isLive(version.type) ? "\(version.type.rawValue)/\(version.number)"
                        : "\(version.type.rawValue)/\(version.content.hashValue)")
            }
        }
    }

    /// A version that builds on a deleted one: its text on the way, or why it isn't shown.
    @ViewBuilder private var missingText: some View {
        if let wanted, unread != wanted {
            ProgressView(L("Opening…")).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if wanted != nil {
            PanelMessage(text: L("The whole text of this version couldn't be loaded."), symbol: "exclamationmark.triangle") {
                Button(L("Try Again")) { unread = nil; tries += 1 }
            }
        } else if version.number == count && (store.transcript.items.writing.contains(version.messageID)
                    || store.transcript.leaf.map(store.transcript.items.writing.contains) == true) {
            // It is asked for once the reply has ended.
            ProgressView(L("Opening…")).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if version.number == count && store.transcript.items.resting.contains(version.messageID) {
            PanelMessage(text: L("This version can be shown once the reply has finished."), symbol: "clock")
        } else {
            PanelMessage(text: L("This version can't be shown because it builds on a deleted one."),
                         symbol: "exclamationmark.triangle") {
                if version.number < count { Button(L("Open the Current Version")) { show(count) } }
            }
        }
    }

    private func readWhole() async {
        guard let key = wanted else { return }
        unread = nil
        let text = await store.chatActions.wholeArtifact?(artifact.identifier)
        if text == nil, !Task.isCancelled, wanted == key { unread = key }
    }

    private func warmEditor() {
        if let folder = EditorSurface.folder(in: .main) { EditorSurface.warm(folder: folder) }
    }

    private func show(_ number: Int) {
        guard number >= 1, number <= count else { return }
        store.present(.artifact(artifact.identifier, version: artifact.pick(number)))
    }
}

/// A line under the controls that says something about what is shown.
struct PanelNote<Trailing: View>: View {
    let text: String
    var symbol = "info.circle"
    @ViewBuilder var trailing: Trailing

    var body: some View {
        Flow(spacing: 8) {
            Label(text, systemImage: symbol).textFont(12).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            trailing
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sunken)
        .accessibilityElement(children: .contain)
    }
}

extension PanelNote where Trailing == EmptyView {
    init(text: String, symbol: String = "info.circle") {
        self.init(text: text, symbol: symbol) { EmptyView() }
    }
}

/// What stands in the panel when there is nothing to draw.
struct PanelMessage<Actions: View>: View {
    let text: String
    var symbol = "doc"
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).textFont(24).foregroundStyle(Color.inkFaint).accessibilityHidden(true)
            Text(verbatim: text).textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension PanelMessage where Actions == EmptyView {
    init(text: String, symbol: String = "doc") {
        self.init(text: text, symbol: symbol) { EmptyView() }
    }
}

/// The Mac's share menu for a copy made when it is asked for.
struct ShareButton: NSViewRepresentable {
    let file: () -> URL?

    final class Holder: NSObject {
        var file: () -> URL? = { nil }
        @MainActor @objc func share(_ button: NSButton) {
            guard let url = file() else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSButton {
        let image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: L("Share")) ?? NSImage()
        let button = NSButton(image: image, target: context.coordinator, action: #selector(Holder.share(_:)))
        button.isBordered = false
        button.toolTip = L("Share")
        button.setAccessibilityLabel(L("Share"))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.file = file
        button.isEnabled = context.environment.isEnabled
    }
}
