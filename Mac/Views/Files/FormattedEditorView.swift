import AppKit
import CereaCore
import SwiftUI

/// The document as it reads, edited in place: the web interface's editor in a sealed page
/// (`EditorSurface`). The Markdown in `editor.text` stays the truth; blocks that are not touched
/// stay as they were written.
struct FormattedEditorView: View {
    let store: MacStore
    @Bindable var editor: DocumentEditor
    let locked: Bool
    /// The page can't be used: why, to say beside the Markdown that is edited instead.
    let unavailable: (String) -> Void
    @State private var page = FormattedEditing()
    @State private var link: ExternalLink? = nil
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            if let problem = editor.pictureProblem {
                PanelNote(text: PictureProblem.words(problem), symbol: "exclamationmark.triangle") {
                    Button(L("Dismiss")) { editor.pictureProblem = nil }.controlSize(.small)
                }
            }
            if page.finding { EditorFindBar(page: page) }
            ZStack {
                EditorPageHost(page: page, look: look)
                if !page.ready {
                    ProgressView(page.waiting ? L("Waiting for the last words you typed…") : L("Opening…"))
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(LinkQuestion(link: $link, open: store.actions.openLink))
        .onAppear {
            // The window was closed and opened again: the view that left is over.
            if page.retired { page = FormattedEditing() }
            page.ask = { $link.ask($0) }
            page.failed = unavailable
            page.start(store: store, editor: editor, locked: locked)
        }
        .onDisappear { page.retire() }
        .onChange(of: editor.text) { _, text in page.show(text) }
        .onChange(of: locked) { _, locked in
            page.lock(locked)
            // Pictures that arrived meanwhile have waited.
            if !locked, !editor.arrived.isEmpty { Task { await editor.collectPending() } }
        }
        // Pictures that were added while the Markdown was shown.
        .onChange(of: editor.arrived.count, initial: true) {
            if !editor.arrived.isEmpty { Task { await editor.collectPending() } }
        }
    }

    private var look: EditorLook { EditorLook(scale: scale, dark: colorScheme == .dark, high: contrast == .increased) }
}

enum PictureProblem {
    static func words(_ problem: LiveProblem) -> String {
        problem == .unsupportedFile ? L("Only pictures can be added here.")
            : problem == .tooLarge ? L("This picture is too large. Pictures can be up to 30 MB.")
            : L("The picture could not be added.")
    }
}

/// How the page is to look.
struct EditorLook: Equatable {
    var scale: CGFloat
    var dark: Bool
    var high: Bool

    /// The app's own colours, as the page's variables.
    @MainActor func colors() -> [String: String] {
        let name: NSAppearance.Name = high ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        guard let appearance = NSAppearance(named: name) else { return [:] }
        let wanted: [String: NSColor] = [
            "--colour-surface": Palette.page, "--colour-surface-sunken": Palette.sunken, "--colour-border": Palette.line,
            "--colour-border-strong": Palette.lineStrong, "--colour-border-quiet": Palette.line,
            "--colour-text": Palette.ink, "--colour-text-muted": Palette.inkMuted, "--colour-accent": Palette.accent,
            "--colour-danger": Palette.danger,
        ]
        var out: [String: String] = [:]
        appearance.performAsCurrentDrawingAppearance {
            for (name, color) in wanted {
                guard let c = color.usingColorSpace(.sRGB) else { continue }
                out[name] = String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()),
                                   Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
            }
        }
        return out
    }
}

/// What joins one view of the editor's page to the edit.
@MainActor @Observable
final class FormattedEditing {
    /// The document is shown and can be typed in.
    private(set) var ready = false
    /// An earlier view's page still holds words: they come before this one opens.
    private(set) var waiting = false
    /// The view this belongs to left the screen.
    private(set) var retired = false
    var finding = false
    var words = ""
    /// The words were not found.
    private(set) var missed = false
    /// How often the find field was asked for, so that it takes the keyboard again.
    private(set) var findAsked = 0

    @ObservationIgnored var ask: (@MainActor (URL) -> Void)?
    @ObservationIgnored var failed: ((String) -> Void)?
    @ObservationIgnored private var surface: EditorSurface?
    @ObservationIgnored private var sync = EditorPage.Sync()
    @ObservationIgnored private weak var editor: DocumentEditor?
    @ObservationIgnored private weak var store: MacStore?
    @ObservationIgnored private var container: NSView?
    @ObservationIgnored private var look = EditorLook(scale: 1, dark: false, high: false)
    @ObservationIgnored private var locked = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var retiring: Task<Void, Never>?
    @ObservationIgnored private var over = false
    /// What had the keyboard when the view appeared.
    @ObservationIgnored private weak var keyboard: NSResponder?

    /// Longer than this, and the page is said not to start.
    private static let patience = Duration.seconds(10)

    private static var cantStart: String { L("The formatted editor couldn't start, so the Markdown is shown.") }

    func start(store: MacStore, editor: DocumentEditor, locked: Bool) {
        guard starting == nil, !over else { return }
        self.store = store
        self.editor = editor
        self.locked = locked
        guard EditorSurface.canSeal else {
            return give(up: L("This Mac can't open pages safely, so the Markdown is shown."))
        }
        guard editor.text.utf8.count <= EditorPage.longest else {
            return give(up: Self.tooLong)
        }
        guard let folder = EditorSurface.folder(in: .main) else { return give(up: Self.cantStart) }
        keyboard = NSApp.keyWindow?.firstResponder
        // Where another view of this edit still holds words, they come first.
        let earlier = editor.collect
        editor.collect = {
            await earlier?()
            await self.collect()
        }
        editor.whenClosed { self.end() }
        starting = Task { @MainActor in
            await earlier?()
            // A page is not opened over words that have not arrived: they would be lost.
            while editor.holding, let earlier, !over {
                waiting = true
                try? await Task.sleep(for: .seconds(1))
                await earlier()
            }
            waiting = false
            guard !over else { return }
            guard let surface = await EditorSurface.take(folder: folder) else { return give(up: Self.cantStart) }
            guard !over else { return surface.close() }
            attach(surface)
            try? await Task.sleep(for: Self.patience)
            if !ready, !over { give(up: Self.cantStart) }
        }
    }

    private func give(up why: String) {
        guard !over else { return }
        over = true
        surface?.close()
        surface = nil
        // A page that was never shown held nothing: what an earlier one holds stays counted.
        if ready { editor?.holding = false }
        ready = false
        failed?(why)
    }

    /// The process of a page that left the screen ended.
    private func lost() {
        surface?.close()
        surface = nil
        guard ready, let editor, editor.holding else { return }
        editor.holding = false
        editor.lostWords = true
    }

    /// The edit is over, saved or thrown away.
    private func end() {
        over = true
        starting?.cancel()
        surface?.close()
        surface = nil
    }

    private func attach(_ surface: EditorSurface) {
        self.surface = surface
        surface.message = { [weak self] in self?.take($0) }
        surface.stopped = { [weak self] in
            guard let self else { return }
            guard !over else { return lost() }
            give(up: L("The formatted editor stopped, so the Markdown is shown. Check the last words you typed."))
        }
        surface.command = { [weak self] in self?.run($0) }
        surface.picture = { [weak self] in await self?.picture($0) }
        place()
        if surface.loaded { open() }
    }

    /// The view the page stands in.
    func host(_ view: NSView) {
        container = view
        place()
    }

    private func place() {
        guard !retired, let container, let webView = surface?.webView, webView.superview !== container else { return }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        // Seen only once the document is in it.
        webView.alphaValue = ready ? 1 : 0
        container.addSubview(webView)
        dress()
    }

    func show(look: EditorLook) {
        guard look != self.look else { return }
        self.look = look
        dress()
    }

    private func dress() {
        guard let surface, let webView = surface.webView else { return }
        webView.pageZoom = look.scale
        if surface.loaded { surface.appearance(dark: look.dark, colors: look.colors()) }
    }

    private func open() {
        guard let surface, let editor, let store else { return }
        dress()
        let doc = sync.give(editor.text)
        surface.open(doc: doc, markdown: editor.text, labels: Self.labels, readOnly: locked,
                     upload: uploads(store))
    }

    private func uploads(_ store: MacStore) -> Bool { store.documentCalls && !store.samplePanel }

    private static var tooLong: String {
        L("This document is too long for the formatted editor, so the Markdown is shown.")
    }

    /// The text changed somewhere else, as when the assistant's version was taken: the page shows it.
    func show(_ text: String) {
        guard !over, surface?.loaded == true, sync.changedElsewhere(text) else { return }
        guard text.utf8.count <= EditorPage.longest else { return give(up: Self.tooLong) }
        open()
    }

    func lock(_ value: Bool) {
        locked = value
        surface?.setReadonly(value)
        // What was typed just before the page became read only.
        if value { Task { await flush() } }
    }

    private func take(_ message: EditorPage.Message) {
        guard let surface, let editor else { return }
        switch message {
        case .loaded:
            open()
        case .ready(let doc):
            guard doc == sync.doc else { return }
            surface.setReadonly(locked)
            let first = !ready
            ready = true
            surface.webView?.alphaValue = 1
            #if DEBUG
            EditorSurface.latest = surface
            #endif
            // Not taken away from where the user has gone meanwhile.
            if first, !locked, !over, let window = surface.webView?.window,
               window.firstResponder === keyboard || window.firstResponder === window { surface.focus() }
        case .openFailed(let doc):
            guard doc == sync.doc else { return }
            give(up: Self.cantStart)
        case .pending(let doc, let seq):
            if sync.hears(doc: doc, seq: seq) { editor.holding = true }
        case .changed(let doc, let seq, let markdown):
            if sync.hears(doc: doc, seq: seq) { take(doc: doc, markdown: markdown) }
            closeIfDone()
        case .tooLong(let doc, let seq):
            guard sync.hears(doc: doc, seq: seq) else { return }
            editor.holding = true
            editor.overLong = true
        case .picture(let id, let name, let data):
            guard !locked, let store, uploads(store) else { return surface.pictureElsewhere(id) }
            add(picture: data, name: name, id: id)
        case .pictureProblem(let problem):
            // The page knows only that it failed; a reason that is already said stays.
            if problem != .other || editor.pictureProblem == nil { editor.pictureProblem = problem }
        case .link(let href):
            if let url = ExternalLink(href)?.url { ask?(url) }
        case .copy(let text):
            copyToPasteboard(text)
        case .error(let what):
            NSLog("Cerea: the document editor: %@", what)
        }
    }

    private func take(doc: Int, markdown: String) {
        guard let editor else { return }
        editor.holding = false
        if let text = sync.take(doc: doc, markdown: markdown, over: editor.text) { editor.text = text }
    }

    /// Stores a picture added by hand as a file of the chat; the page is given its reference.
    private func add(picture data: Data, name: String, id: Int) {
        guard let editor, let surface else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: file)
        } catch {
            editor.pictureProblem = .other
            return surface.pictureFailed(id)
        }
        let alt = (name as NSString).deletingPathExtension
        Task { @MainActor in
            await editor.uploadPicture(file: file, name: name) { result in
                switch result {
                case .success(let reference):
                    // A page that left, or a locked document: the picture waits for its place.
                    if !over, !locked, !surface.dead, await surface.pictureAdded(id, reference: reference) { return }
                    surface.pictureElsewhere(id)
                    editor.keep(DocumentEditor.Picture(alt: alt, reference: reference))
                case .failure:
                    surface.pictureFailed(id)
                }
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func picture(_ hash: String) async -> Data? {
        guard let store, store.documentCalls, let context = store.pages, let chat = editor?.conversation,
              !chat.isEmpty else { return nil }
        let client = context.client
        guard case .success(let data)? = await context.attempt({
            try await client.documentPicture(conversation: chat, sha256: hash)
        }) else { return nil }
        return data
    }

    /// Takes into the edit what the page holds. Returns once it has, or once the page did not answer.
    func collect() async {
        await retiring?.value
        await flush()
        closeIfDone()
    }

    private func flush() async {
        guard ready, let surface, let editor, !sync.changedElsewhere(editor.text) else { return }
        guard let now = await surface.flush() else {
            // No answer: what it may hold is counted as unsaved.
            if !surface.dead { editor.holding = true }
            return
        }
        if sync.hears(doc: now.doc, seq: now.seq) { take(doc: now.doc, markdown: now.markdown) }
    }

    /// A page that left the screen is closed once it holds nothing.
    private func closeIfDone() {
        // One that never showed the document holds nothing.
        guard retired, retiring == nil, !ready || editor?.holding != true else { return }
        surface?.close()
        surface = nil
    }

    /// The view goes: the last words are taken, and then the page is closed. A page that does not
    /// answer is kept, so that a later save can ask again.
    func retire() {
        guard !over else { return }
        over = true
        retired = true
        starting?.cancel()
        // Out of the way of a view that may take its place; it answers there as well.
        surface?.webView?.removeFromSuperview()
        retiring = Task { @MainActor in
            await flush()
            retiring = nil
            closeIfDone()
        }
    }

    // MARK: Keys and find

    private func run(_ command: EditorSurface.Command) {
        switch command {
        case .save:
            guard let editor, !locked, editor.state != .saving, editor.state != .conflict else { return }
            Task { await editor.save() }
        case .find:
            finding = true
            findAsked += 1
        case .findNext: find(backwards: false)
        case .findPrevious: find(backwards: true)
        }
    }

    func find(backwards: Bool) {
        guard !words.isEmpty else {
            finding = true
            findAsked += 1
            return
        }
        surface?.find(words, backwards: backwards) { [weak self] found in self?.missed = !found }
    }

    func stopFinding() {
        finding = false
        missed = false
        surface?.focus()
    }

    // MARK: Words

    private static var labels: [String: Any] {
        [
            "toolbar": L("Formatting"), "more": L("More formatting"), "imageUpload": L("Upload a picture"),
            "imagePlaceholder": L("Paste a link, or upload a picture"), "imageCaption": L("Add a caption"),
            "placeholder": L("Write here, or type / for more"), "paragraph": L("Paragraph"),
            "headings": (1...6).map { L("Heading \(String($0))") }, "text": L("Text"), "quote": L("Quote"),
            "divider": L("Divider"), "lists": L("Lists"), "bulletList": L("Bulleted List"),
            "orderedList": L("Numbered List"), "taskList": L("Checklist"), "advanced": L("Insert"),
            "codeBlock": L("Code Block"), "table": L("Table"), "image": L("Picture"),
            "inlineEquation": L("Inline Equation"), "equationBlock": L("Equation Block"), "bold": L("Bold"),
            "italic": L("Italic"), "strikethrough": L("Strikethrough"), "code": L("Code"), "link": L("Link"),
            "linkConfirm": L("Apply"), "linkPlaceholder": L("Paste a link"), "preview": L("Preview"),
            "previewHide": L("Hide"), "previewEdit": L("Edit"), "diagramDrawing": L("Drawing the diagram…"),
            "diagramError": L("This diagram could not be drawn: \(String("{reason}"))"),
            "diagramErrorGeneric": L("This diagram could not be drawn."),
            "pictureNotLoaded": L("This picture is not loaded."),
        ]
    }
}

private struct EditorFindBar: View {
    @Bindable var page: FormattedEditing
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField(L("Find"), text: $page.words)
                .textFieldStyle(.roundedBorder).textFont(12).focused($focused)
                .onSubmit { page.find(backwards: false) }
                .onExitCommand { page.stopFinding() }
            if page.missed { Text(L("Not found")).textFont(11).foregroundStyle(Color.inkFaint).fixedSize() }
            IconButton(symbol: "chevron.up", label: L("Find Previous")) { page.find(backwards: true) }
            IconButton(symbol: "chevron.down", label: L("Find Next")) { page.find(backwards: false) }
            IconButton(symbol: "xmark", label: L("Close")) { page.stopFinding() }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .onChange(of: page.findAsked, initial: true) { focused = true }
    }
}

private struct EditorPageHost: NSViewRepresentable {
    let page: FormattedEditing
    let look: EditorLook

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        page.host(container)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        page.host(view)
        page.show(look: look)
    }
}
