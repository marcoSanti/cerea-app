#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The page of the formatted editor as its session uses it (`Shared/EditorWebView.swift`).
@MainActor
public protocol EditorPageHandle: AnyObject {
    /// The page's script runs, and can be given a document.
    var loaded: Bool { get }
    /// The page is closed, or its process ended.
    var dead: Bool { get }
    func open(doc: Int, markdown: String, readOnly: Bool)
    func setReadonly(_ value: Bool)
    /// What the editor holds now; nil when the page did not answer.
    func flush() async -> (doc: Int, seq: Int, markdown: String)?
    /// Whether the page put the picture into its text; nil when it did not answer.
    func pictureAdded(_ id: Int, reference: String) async -> Bool?
    func pictureElsewhere(_ id: Int)
    func pictureFailed(_ id: Int)
    func close()
}

/// One view of the formatted editor's page, from its start to its end: what the page says goes into
/// the edit, and a page that left the screen is kept for as long as it holds something.
///
/// `editor.holding` says that the page has words the edit does not; while it does, no other page is
/// opened over them. It is cleared when they arrive, and when they never can (`editor.lostWords`):
/// the page ended, the text moved on without it, or the user goes on without them.
@MainActor @Observable
public final class EditorSession {
    public enum Failure: Equatable, Sendable { case tooLong, cantStart, stopped }

    /// The document is shown and can be typed in.
    public private(set) var ready = false
    /// An earlier view's page still holds words: they come before this one opens.
    public private(set) var waiting = false
    /// The view this belongs to left the screen.
    public private(set) var retired = false

    /// The page can't be used; said once.
    @ObservationIgnored public var failed: (@MainActor (Failure) -> Void)?
    /// A document is in the page; true the first time.
    @ObservationIgnored public var shown: (@MainActor (Bool) -> Void)?
    /// Whether pictures can be added.
    @ObservationIgnored public var uploads = false

    @ObservationIgnored private var page: (any EditorPageHandle)?
    @ObservationIgnored private var sync = EditorPage.Sync()
    @ObservationIgnored private weak var editor: DocumentEditor?
    @ObservationIgnored private var locked = false
    /// The page said it has words that it has not sent.
    @ObservationIgnored private var unsent = false
    @ObservationIgnored private var over = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var retiring: Task<Void, Never>?
    /// The last picture on its way: they are placed in the order they were handed over.
    @ObservationIgnored private var placing: Task<Void, Never>?

    public init() {}

    /// Opens a page for the edit, once no earlier one holds words. `patience`: a page that shows
    /// nothing for this long is given up.
    public func start(_ editor: DocumentEditor, locked: Bool, patience: Duration = .seconds(10),
                      retry: Duration = .seconds(1), make: @escaping @MainActor () async -> (any EditorPageHandle)?,
                      attached: @escaping @MainActor (any EditorPageHandle) -> Void = { _ in }) {
        guard starting == nil, !over else { return }
        self.editor = editor
        self.locked = locked
        guard EditorPage.fits(editor.text) else { return give(up: .tooLong) }
        let earlier = editor.collect
        editor.collect = {
            await earlier?()
            await self.collect()
        }
        editor.whenClosed { self.end() }
        editor.whenAbandoned { self.abandon() }
        starting = Task {
            await earlier?()
            while editor.holding, let earlier, !over {
                waiting = true
                editor.unread = true
                try? await Task.sleep(for: retry)
                await earlier()
            }
            waiting = false
            guard !over else { return }
            guard let page = await make() else { return give(up: .cantStart) }
            guard !over else { return page.close() }
            self.page = page
            attached(page)
            if page.loaded { open() }
            try? await Task.sleep(for: patience)
            if !ready, !over { give(up: .cantStart) }
        }
    }

    // MARK: What the page says

    public func receive(_ message: EditorPage.Message) {
        guard let editor else { return }
        switch message {
        case .loaded:
            open()
        case .ready(let doc):
            guard doc == sync.doc, let page else { return }
            page.setReadonly(locked)
            let first = !ready
            ready = true
            shown?(first)
        case .openFailed(let doc):
            if doc == sync.doc { give(up: .cantStart) }
        case .pending(let doc, let seq):
            if sync.hears(doc: doc, seq: seq) {
                unsent = true
                editor.holding = true
            } else if doc < sync.doc {
                // Typed into a document that was already being replaced.
                editor.lostWords = true
            }
        case .changed(let doc, let seq, let markdown):
            if sync.hears(doc: doc, seq: seq) { take(doc: doc, markdown: markdown) }
            closeIfDone()
        case .tooLong(let doc, let seq):
            guard sync.hears(doc: doc, seq: seq) else { return }
            unsent = true
            editor.holding = true
            editor.overLong = true
        case .picture(let id, let name, let data):
            add(picture: data, name: name, id: id)
        case .pictureProblem(let problem):
            // The page knows only that it failed; a reason that is already said stays.
            if problem != .other || editor.pictureProblem == nil { editor.pictureProblem = problem }
        case .link, .copy, .error:
            break
        }
    }

    private func take(doc: Int, markdown: String) {
        guard let editor else { return }
        unsent = false
        editor.holding = false
        guard !sync.changedElsewhere(editor.text) else {
            // The text moved on: what the page has beyond the old one has no place any more.
            if markdown != sync.known { editor.lostWords = true }
            return
        }
        if let text = sync.take(doc: doc, markdown: markdown, over: editor.text) { editor.text = text }
    }

    // MARK: The document

    private func open() {
        guard !over, let page, let editor else { return }
        if editor.holding { lose() }
        unsent = false
        page.open(doc: sync.give(editor.text), markdown: editor.text, readOnly: locked)
    }

    /// The text changed somewhere else, as when the assistant's version was taken: the page shows it.
    public func show(_ text: String) {
        guard !over, page?.loaded == true, sync.changedElsewhere(text) else { return }
        guard EditorPage.fits(text) else { return give(up: .tooLong) }
        open()
    }

    public func lock(_ value: Bool) {
        locked = value
        // The page takes what a field still holds before it stops taking words.
        page?.setReadonly(value)
        if value { Task { await flush() } }
    }

    // MARK: Taking the words

    /// Takes into the edit what the page holds. Returns once it has, or once the page did not answer.
    public func collect() async {
        await retiring?.value
        await flush()
        closeIfDone()
    }

    private func flush() async {
        guard ready, let page, let editor else { return }
        if !sync.changedElsewhere(editor.text) {
            if let now = await page.flush() {
                if sync.hears(doc: now.doc, seq: now.seq) { take(doc: now.doc, markdown: now.markdown) }
            } else if !page.dead {
                // No answer: what it may hold is counted as unsaved.
                editor.holding = true
            } else if retired, self.page != nil {
                // It ended under the question; one that was closed here has nothing more to say.
                lose()
            }
        }
        // A page that left and whose document was since typed elsewhere can't give anything back.
        if retired, self.page != nil, sync.changedElsewhere(editor.text) {
            if unsent { editor.lostWords = true }
            unsent = false
            editor.holding = false
            close()
        }
    }

    /// What the page held is not going to come.
    private func lose() {
        unsent = false
        editor?.holding = false
        editor?.lostWords = true
    }

    // MARK: The end

    /// The view goes: the last words are taken, and then the page is closed. A page that does not
    /// answer is kept, so that a later save can ask again.
    public func retire() {
        guard !over else { return }
        over = true
        retired = true
        starting?.cancel()
        retiring = Task {
            await flush()
            retiring = nil
            closeIfDone()
        }
    }

    /// The process that draws the page ended.
    public func stopped() {
        guard over else { return give(up: .stopped) }
        let held = editor?.holding == true || retiring != nil
        close()
        if ready, held { lose() }
    }

    /// The user goes on without the words a page holds back.
    private func abandon() {
        unsent = false
        if retired {
            close()
        } else if ready {
            give(up: .stopped)
        }
    }

    /// The edit is over, saved or thrown away.
    private func end() {
        over = true
        starting?.cancel()
        close()
    }

    private func close() {
        page?.close()
        page = nil
    }

    /// A page that left the screen is closed once it holds nothing. One that never showed the
    /// document holds nothing.
    private func closeIfDone() {
        if retired, retiring == nil, !ready || editor?.holding != true { close() }
    }

    private func give(up why: Failure) {
        guard !over else { return }
        over = true
        close()
        // A page that was never shown held nothing: what an earlier one holds stays counted.
        if ready {
            if unsent || editor?.holding == true { editor?.lostWords = true }
            editor?.holding = false
        }
        ready = false
        failed?(why)
    }

    // MARK: Pictures

    /// Stores a picture added by hand as a file of the chat; the page is given its reference. Where
    /// the page can't take it any more, the edit keeps it for later.
    private func add(picture data: Data, name: String, id: Int) {
        guard let editor, let page else { return }
        guard uploads else { return page.pictureElsewhere(id) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: file)
        } catch {
            editor.pictureProblem = .other
            return page.pictureFailed(id)
        }
        let alt = (name as NSString).deletingPathExtension
        let before = placing
        placing = Task {
            await editor.uploadPicture(file: file, name: name) { result in
                await before?.value
                switch result {
                case .success(let reference): await place(reference, alt: alt, id: id, on: page)
                case .failure: page.pictureFailed(id)
                }
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func place(_ reference: String, alt: String, id: Int, on page: any EditorPageHandle) async {
        guard let editor else { return }
        var picture = DocumentEditor.Picture(alt: alt, reference: reference)
        if !over, !locked, !page.dead {
            let had = DocumentEditor.count(reference, in: editor.text)
            switch await page.pictureAdded(id, reference: reference) {
            case true?: return
            case false?: break
            case nil:
                // No answer: the page may have put it in all the same, which its text will tell.
                await flush()
                picture.unlessMoreThan = had
            }
        }
        page.pictureElsewhere(id)
        editor.keep(picture)
    }
}
#endif
