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

    /// The app's own colours, as the page's variables, as they are in the view's appearance. That one
    /// has Increase Contrast in it, which no appearance made by name has.
    @MainActor func colors(in appearance: NSAppearance) -> [String: String] {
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

/// What joins one view of the editor's page to the edit: the view and its keys. `EditorSession`
/// (CereaCore) has what is said between the page and the edit.
@MainActor @Observable
final class FormattedEditing {
    let session = EditorSession()
    var ready: Bool { session.ready }
    var waiting: Bool { session.waiting }
    var retired: Bool { session.retired }
    var finding = false
    var words = ""
    /// The words were not found.
    private(set) var missed = false
    /// How often the find field was asked for, so that it takes the keyboard again.
    private(set) var findAsked = 0

    @ObservationIgnored var ask: (@MainActor (URL) -> Void)?
    @ObservationIgnored var failed: ((String) -> Void)?
    @ObservationIgnored private var surface: EditorSurface?
    @ObservationIgnored private weak var editor: DocumentEditor?
    @ObservationIgnored private weak var store: MacStore?
    @ObservationIgnored private var container: NSView?
    @ObservationIgnored private var look = EditorLook(scale: 1, dark: false, high: false)
    @ObservationIgnored private var locked = false
    @ObservationIgnored private var started = false
    /// What had the keyboard when the view appeared.
    @ObservationIgnored private weak var keyboard: NSResponder?

    private static var cantStart: String { L("The formatted editor couldn't start, so the Markdown is shown.") }

    private static func words(_ why: EditorSession.Failure) -> String {
        switch why {
        case .tooLong: L("This document is too long for the formatted editor, so the Markdown is shown.")
        case .cantStart: cantStart
        case .stopped: L("The formatted editor stopped, so the Markdown is shown. Check the last words you typed.")
        }
    }

    func start(store: MacStore, editor: DocumentEditor, locked: Bool) {
        guard !started else { return }
        started = true
        self.store = store
        self.editor = editor
        self.locked = locked
        guard EditorSurface.canSeal else {
            failed?(L("This Mac can't open pages safely, so the Markdown is shown."))
            return
        }
        guard let folder = EditorSurface.folder(in: .main) else {
            failed?(Self.cantStart)
            return
        }
        keyboard = NSApp.keyWindow?.firstResponder
        session.uploads = store.documentCalls && !store.samplePanel
        session.failed = { [weak self] why in self?.failed?(Self.words(why)) }
        session.shown = { [weak self] first in self?.shown(first: first) }
        session.start(editor, locked: locked, make: { await EditorSurface.take(folder: folder) },
                      attached: { [weak self] page in
                          if let surface = page as? EditorSurface { self?.attach(surface) }
                      })
    }

    private func attach(_ surface: EditorSurface) {
        self.surface = surface
        surface.labels = Self.labels
        surface.uploads = session.uploads
        // The session is kept by the page, so that what a page says after its view left is heard.
        surface.message = { [weak self, session] message in
            if case .loaded = message { self?.dress() }
            session.receive(message)
            self?.take(message)
        }
        surface.stopped = { [session] in session.stopped() }
        surface.command = { [weak self] in self?.run($0) }
        surface.picture = { [weak self] in await self?.picture($0) }
        place()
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
        if surface.loaded { surface.appearance(dark: look.dark, colors: look.colors(in: webView.effectiveAppearance)) }
    }

    private func shown(first: Bool) {
        guard let surface else { return }
        surface.webView?.alphaValue = 1
        #if DEBUG
        EditorSurface.latest = surface
        #endif
        // Not taken away from where the user has gone meanwhile.
        if first, !locked, !retired, let window = surface.webView?.window,
           window.firstResponder === keyboard || window.firstResponder === window { surface.focus() }
    }

    func show(_ text: String) { session.show(text) }

    func lock(_ value: Bool) {
        locked = value
        session.lock(value)
    }

    /// What only the view can do of what the page says.
    private func take(_ message: EditorPage.Message) {
        switch message {
        case .link(let href):
            if let url = ExternalLink(href)?.url { ask?(url) }
        case .copy(let text):
            copyToPasteboard(text)
        case .error(let what):
            NSLog("Cerea: the document editor: %@", what)
        default:
            break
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

    func retire() {
        // Out of the way of a view that may take its place; it answers there as well.
        surface?.webView?.removeFromSuperview()
        session.retire()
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
