#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A hand edit of a Markdown or table artifact while it is made. Saving makes a new version; the
/// assistant and the user take turns, so while a reply holds the document it is saved and locked.
@MainActor
@Observable
public final class DocumentEditor {
    public enum State: Equatable, Sendable {
        case editing, saving
        /// The assistant is writing: nothing can be typed.
        case locked
        /// Changed by someone else since it was opened; what was typed is still here.
        case conflict
        case failed(LiveProblem)
    }

    public let conversation: String
    public let identifier: String
    public let kind: ArtifactKind
    public var text: String
    public private(set) var state = State.editing
    /// The version the text is at: the session's start, or what its own save made of it.
    public private(set) var base: Int
    public private(set) var message: String
    /// The assistant holds the document: nothing can be typed until it gives it back.
    public private(set) var held = false
    /// Known once a save was refused because the chat itself is deleted: nothing of it can be saved.
    @ObservationIgnored public private(set) var chatDeleted = false
    /// Takes into `text` what is still being typed somewhere else, such as a table's cell. While
    /// it is set there is something unsaved.
    public var pending: (@MainActor () -> Void)?
    /// Takes into `text` what a view that answers later still holds, such as the formatted editor's
    /// page. It gives up after a while, so that nothing waits for ever.
    @ObservationIgnored public var collect: (@MainActor () async -> Void)?
    /// Such a view holds typed words that are not in `text` yet.
    public var holding = false {
        didSet { if !holding { unread = false; overLong = false } }
    }
    /// A save or a change of view could not get those words: said while they are held.
    public var unread = false
    /// They are too long to be handed over.
    public var overLong = false
    /// A view that was gone from the screen stopped with words it held: they are to be checked.
    public var lostWords = false {
        didSet { if lostWords { losses += 1 } }
    }
    /// Counts the times words were found lost: a save or a quit sees whether it happened under it.
    @ObservationIgnored public private(set) var losses = 0
    /// What a view does when the edit ends.
    @ObservationIgnored private var closing: [@MainActor () -> Void] = []
    /// What a view does when the user goes on without the words it holds back.
    @ObservationIgnored private var abandoned: [@MainActor () -> Void] = []
    /// The table that is edited as a grid, while one is.
    public private(set) var grid: TableEditing?
    /// A picture that is in the chat and not yet in the text.
    public struct Picture: Equatable, Sendable {
        public var alt: String
        public var reference: String
        /// Set where a view may have put it in without saying so: it is dropped once the text
        /// shows the reference more often than this.
        public var unlessMoreThan: Int?
        public init(alt: String, reference: String, unlessMoreThan: Int? = nil) {
            self.alt = alt
            self.reference = reference
            self.unlessMoreThan = unlessMoreThan
        }
    }
    /// Pictures on their way to the chat.
    public private(set) var adding = 0
    /// Those that arrived and wait for a place in the text.
    public private(set) var arrived: [Picture] = []
    /// Why a picture could not be added, until it is dismissed.
    public var pictureProblem: LiveProblem?
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var saved: String
    /// One for each editing session: the server keeps one version for each, and refuses a save
    /// when the document moved on from `start`, the version that session began on.
    @ObservationIgnored public private(set) var key = UUID().uuidString.lowercased()
    @ObservationIgnored private var start: Int
    /// The last message of the branch shown when the session, or the version it now starts from, was seen.
    @ObservationIgnored private var leaf: String? = nil
    @ObservationIgnored private var context: PageContext?
    @ObservationIgnored private var beating: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Bool, Never>?
    /// A newer version that arrived while a save was under way, and the branch it was on.
    @ObservationIgnored private var later: (version: ArtifactVersion, leaf: String?)?
    /// Called after a version was made: the chat is read again.
    @ObservationIgnored public var changed: () -> Void = {}

    public init(_ context: PageContext, conversation: String, identifier: String, version: ArtifactVersion,
                leaf: String? = nil) {
        self.leaf = leaf
        self.context = context; self.conversation = conversation; self.identifier = identifier
        kind = version.type; text = version.content; saved = version.content
        base = version.number; start = version.number; message = version.messageID
    }

    /// For sample screens: it saves nothing.
    public init(sample identifier: String, version: ArtifactVersion, state: State = .editing) {
        context = nil; conversation = ""; self.identifier = identifier
        kind = version.type; text = version.content; saved = version.content
        base = version.number; start = version.number; message = version.messageID
        self.state = state
    }

    public var dirty: Bool {
        pending != nil || holding || text != saved || grid?.changed == true || adding > 0 || !arrived.isEmpty
    }

    /// Waits for what a view still holds, then takes all that is not in `text` yet.
    public func collectPending() async {
        await collect?()
        takePending()
    }

    /// Takes into `text` all that is not there yet. While the assistant holds the document, an open
    /// grid and pictures stay as they are, for later. So do pictures while a view holds words: they
    /// would change the text under it.
    public func takePending() {
        let take = pending
        pending = nil
        take?()
        guard !held, state != .locked else { return }
        takeGrid()
        if !holding { takePictures() }
    }

    public func editTable(_ table: MarkdownTable) { grid = TableEditing(table) }
    public func closeTable() { grid = nil }

    private func takeGrid() {
        guard let grid, case .change(let change) = grid.outcome(in: text) else { return }
        text = change.applied(to: text)
        if !grid.written(into: text) { self.grid = nil }
    }

    /// Puts a picture from a file into the chat, to be put into the text once it is there.
    /// `temporary`: the app made the file, and its folder, for this.
    public func insertPicture(file: URL, name: String, temporary: Bool = false) {
        pictureProblem = nil
        adding += 1
        let alt = (name as NSString).deletingPathExtension
        Task {
            let result = await addPicture(file: file, name: name)
            if temporary { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            defer { adding -= 1 }
            guard !ended else { return }
            switch result {
            case .success(let reference): arrived.append(Picture(alt: alt, reference: reference))
            case .failure(let problem): pictureProblem = problem
            case nil: pictureProblem = .other
            }
        }
    }

    /// A picture that is in the chat and that the view it was added in could not place.
    public func keep(_ picture: Picture) {
        if !ended { arrived.append(picture) }
    }

    public func whenClosed(_ action: @escaping @MainActor () -> Void) { closing.append(action) }

    public func whenAbandoned(_ action: @escaping @MainActor () -> Void) { abandoned.append(action) }

    /// A view that never answers is not waited for any more: what it holds is given up.
    public func goOnWithoutHeld() {
        for action in abandoned { action() }
        holding = false
        lostWords = true
    }

    static func count(_ reference: String, in text: String) -> Int { text.components(separatedBy: reference).count - 1 }

    /// The pictures that wait, for whoever puts them where the cursor is.
    public func takeArrived() -> [Picture] {
        let out = arrived.filter { picture in
            picture.unlessMoreThan.map { Self.count(picture.reference, in: text) <= $0 } ?? true
        }
        arrived = []
        return out
    }

    /// Those that wait go to the end of the text.
    public func takePictures() {
        for picture in takeArrived() {
            text = MarkdownEditing.change(.picture(alt: picture.alt, reference: picture.reference), in: text,
                                          location: (text as NSString).length, length: 0).applied(to: text)
        }
    }

    /// Says every few seconds that the editor is open, and hears whether the assistant took the turn.
    public func start(every interval: Duration = .seconds(3)) {
        beating?.cancel()
        beating = Task { [weak self] in
            while !Task.isCancelled {
                await self?.beat()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// No more beats; `start` begins them again.
    public func pause() {
        beating?.cancel()
        beating = nil
    }

    /// Goes on with the sign-in that holds now, after the one it was made with was closed. The
    /// caller sees to it that the account is the same: another account's edits are thrown away first.
    public func rebind(_ context: PageContext) {
        if self.context?.closed == true { self.context = context }
    }

    /// Puts a picture from a file into the chat's documents; returns what the Markdown is to hold.
    /// Nil: there is no account any more.
    public func addPicture(file: URL, name: String) async -> Result<String, LiveProblem>? {
        guard let context, !context.closed else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: file), let head = try? handle.read(upToCount: 12) else {
            return .failure(.other)
        }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.close()
        guard let type = RasterPicture.type(of: head) else { return .failure(.unsupportedFile) }
        guard size <= UInt64(RasterPicture.limit) else { return .failure(.tooLarge) }
        let client = context.client, conversation = conversation
        return await context.attempt {
            let upload = try await client.upload(file: file, name: name, type: type)
            return try await client.addDocumentPicture(conversation: conversation, uploadID: upload.id).ref
        }
    }

    /// As `addPicture`, for a view that puts the reference into its own text: `place` is given the
    /// answer, and until it returns the edit counts as unsaved and a save waits.
    public func uploadPicture(file: URL, name: String,
                              place: @MainActor (Result<String, LiveProblem>) async -> Void) async {
        pictureProblem = nil
        adding += 1
        defer { adding -= 1 }
        let result = await addPicture(file: file, name: name) ?? .failure(.other)
        if case .failure(let problem) = result { pictureProblem = problem }
        await place(ended ? .failure(.other) : result)
    }

    public func beat() async {
        guard let context, !context.closed else { return }
        let client = context.client, conversation = conversation, identifier = identifier, key = key
        guard let answer = await context.attempt({
            try await client.documentEditor(conversation: conversation, identifier: identifier, key: key, .beat)
        }), case .success(let taken) = answer else { return }
        guard taken else {
            held = false
            if state == .locked { state = .editing }
            return
        }
        if !held {
            // Nothing more is typed, and what was typed is saved before the assistant writes.
            takePending()
            held = true
            if state != .conflict, await save(beforeAssistant: true) { state = .locked }
        }
        // Also when nothing could be saved, so that the assistant does not wait.
        let current = self.key
        _ = await context.attempt {
            try await client.documentEditor(conversation: conversation, identifier: identifier, key: current, .ack)
        }
    }

    /// The assistant's newer version, shown once it gave the turn back and nothing is unsaved.
    public func follow(_ version: ArtifactVersion, leaf: String? = nil) {
        guard version.number > base, version.complete, !version.deleted, !version.partial else { return }
        if state == .saving {
            later = (version, leaf)
        } else if !holding && (text == version.content || (text == saved && pending == nil && grid?.changed != true)) {
            text = version.content; saved = version.content
            move(to: version, leaf: leaf)
            if state == .conflict { state = .editing }
        } else {
            state = .conflict
        }
    }

    /// The text now starts from a version this session did not make: that is a session of its own.
    private func move(to version: ArtifactVersion, leaf: String?) {
        if let leaf { self.leaf = leaf }
        base = version.number; start = version.number; message = version.messageID
        let old = key
        key = UUID().uuidString.lowercased()
        if let context {
            let client = context.client, conversation = conversation, identifier = identifier
            Task {
                _ = await context.attempt {
                    try await client.documentEditor(conversation: conversation, identifier: identifier, key: old, .close)
                }
            }
        }
    }

    /// True when there is nothing left unsaved. A save under way is waited for first; who stops
    /// waiting stops that save too. False also when words were found lost while it saved, so that
    /// the editor does not close before that is said; what there is is saved all the same.
    /// `beforeAssistant`: the last words before the assistant's turn.
    @discardableResult
    public func save(beforeAssistant: Bool = false) async -> Bool {
        let before = losses
        let saved = await saveWords(beforeAssistant: beforeAssistant)
        return saved && (beforeAssistant || losses == before)
    }

    private func saveWords(beforeAssistant: Bool) async -> Bool {
        // One save at a time. A picture on its way is waited for as well, but not before the
        // assistant's turn: that does not wait. Each wait lets others in, so both are asked again.
        var collected = false
        while true {
            if let running = sending {
                await withTaskCancellationHandler { _ = await running.value } onCancel: { running.cancel() }
                if Task.isCancelled {
                    takePending()
                    return !dirty
                }
            } else if adding > 0, !beforeAssistant {
                if Task.isCancelled { return false }
                try? await Task.sleep(for: .milliseconds(30))
            } else if !collected, let collect {
                // What the formatted editor holds. Others got in meanwhile: all is asked again.
                await collect()
                collected = true
            } else {
                break
            }
        }
        // Discarded while it waited.
        guard !ended else { return false }
        if holding { unread = true }
        takePending()
        // Something that has no place in the text yet keeps the edit unsaved.
        guard text != saved else { return !dirty }
        guard context != nil else { return false }
        let task = Task { () -> Bool in
            defer { sending = nil }
            return await send(beforeAssistant: beforeAssistant)
        }
        sending = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func send(beforeAssistant: Bool) async -> Bool {
        guard let context else { return false }
        let before = state
        state = .saving
        let client = context.client, conversation = conversation, identifier = identifier, key = key
        let message = message, start = start, content = text
        do {
            let answer = try await client.saveDocument(conversation: conversation, identifier: identifier, key: key,
                                                       message: message, baseVersion: start, content: content,
                                                       beforeAssistant: beforeAssistant, leaf: leaf)
            guard !context.closed else { state = before; return false }
            saved = content
            base = answer.version ?? base
            state = before == .locked || held ? .locked : .editing
            changed()
            if let next = later { later = nil; follow(next.version, leaf: next.leaf) }
            return !dirty
        } catch let error as APIError where error.code.known == .conflict {
            state = .conflict
            later = nil
            changed()
            return false
        } catch {
            later = nil
            guard !context.closed else { state = before; return false }
            state = .failed(.other)
            // The words of the failure, as everywhere else.
            if case .failure(let problem)? = await context.attempt({ () -> Bool in throw error }) { state = .failed(problem) }
            if Self.saysGone(error) {
                do { _ = try await client.conversation(conversation) } catch { chatDeleted = Self.saysGone(error) }
            }
            return false
        }
    }

    /// Cerea itself says that it isn't there, not something in front of it.
    private static func saysGone(_ error: any Error) -> Bool {
        guard let error = error as? APIError, error.named else { return false }
        return error.code.known == .not_found || error.code.known == .gone
    }

    /// Keeps what was typed on the newest version instead: the next save writes it over that one.
    public func keepMine(on version: ArtifactVersion, leaf: String? = nil) {
        saved = version.content
        move(to: version, leaf: leaf)
        state = .editing
    }

    /// Ends the session. `saving` false throws away what is unsaved.
    public func close(saving: Bool) async -> Bool {
        if saving, !(await save()) { return false }
        pause()
        pending = nil
        collect = nil
        holding = false
        grid = nil
        arrived = []
        ended = true
        let actions = closing
        closing = []
        abandoned = []
        for action in actions { action() }
        guard let context else { return true }
        let client = context.client, conversation = conversation, identifier = identifier, key = key
        _ = await context.attempt {
            try await client.documentEditor(conversation: conversation, identifier: identifier, key: key, .close)
        }
        return true
    }
}

/// Edits the panel left that are not saved: while a save is under way, and after one that failed.
/// The words stay until they are saved, taken up again or thrown away.
@MainActor
public final class UnsavedEdits {
    private var kept: [String: DocumentEditor] = [:]
    /// Changed files that are not saved, such as PDFs with marks.
    private var keptFiles: [String: FileEdit] = [:]
    public nonisolated init() {}

    private func key(_ conversation: String, _ identifier: String) -> String { conversation + "\n" + identifier }

    public var hasUnsaved: Bool { kept.values.contains { $0.dirty } || keptFiles.values.contains { $0.unsaved } }

    /// A changed file that was taken off the screen without a question. It is not sent: only the
    /// user saves a file.
    public func keep(_ edit: FileEdit) {
        keptFiles[key(edit.target.conversation, edit.target.name)] = edit
    }

    /// The changed files that are kept and not saved.
    public var unsavedFiles: [FileEdit] { keptFiles.values.filter { $0.unsaved } }

    /// Saves them, as the user said. True when none is left.
    public func saveFiles() async -> Bool {
        for (place, edit) in keptFiles {
            let saved = await edit.save()
            if saved || edit.chatDeleted, keptFiles[place] === edit { keptFiles[place] = nil }
        }
        return unsavedFiles.isEmpty
    }

    public func discardFiles() {
        for edit in keptFiles.values { edit.discard() }
        keptFiles = [:]
    }

    /// The kept change of this file, to go on with.
    public func takeFile(conversation: String, name: String, context: PageContext) -> FileEdit? {
        guard let edit = keptFiles.removeValue(forKey: key(conversation, name)) else { return nil }
        // Saved since it was kept: the file is read again.
        guard edit.unsaved else { return nil }
        edit.rebind(context)
        return edit
    }

    /// The chat is deleted: no save of this can ever be taken, so it is not kept.
    private func lost(_ editor: DocumentEditor) -> Bool { editor.chatDeleted }

    /// Keeps the edit and saves it; once saved it is closed. False when it could not be saved and
    /// is kept for later.
    @discardableResult
    public func leave(_ editor: DocumentEditor) -> Task<Bool, Never> {
        editor.pause()
        let place = key(editor.conversation, editor.identifier)
        kept[place] = editor
        return Task {
            let saved = await editor.save()
            // Taken up again meanwhile: it is the panel's.
            guard kept[place] === editor else { return true }
            guard saved || lost(editor) else { return false }
            kept[place] = nil
            _ = await editor.close(saving: false)
            return true
        }
    }

    /// Another sign-in of the same account: what is kept is saved with it.
    public func rebind(_ context: PageContext) {
        for editor in kept.values { editor.rebind(context) }
        for edit in keptFiles.values { edit.rebind(context) }
    }

    /// The kept edit of this artifact, to go on with.
    public func take(conversation: String, identifier: String, context: PageContext) -> DocumentEditor? {
        guard let editor = kept.removeValue(forKey: key(conversation, identifier)) else { return nil }
        editor.rebind(context)
        return editor
    }

    /// The documents. True when none is left unsaved. Changed files are only saved by `saveFiles`.
    public func saveAll() async -> Bool {
        var said = true
        for (place, editor) in kept {
            let losses = editor.losses
            let saved = await editor.save()
            // Words found lost just now: kept, and not to be gone past without a word.
            if editor.losses != losses { said = false }
            guard saved || lost(editor), kept[place] === editor else { continue }
            kept[place] = nil
            _ = await editor.close(saving: false)
        }
        return said && !kept.values.contains { $0.dirty }
    }

    public func discardAll() {
        let all = kept.values
        kept = [:]
        discardFiles()
        for editor in all { Task { _ = await editor.close(saving: false) } }
    }
}
#endif
