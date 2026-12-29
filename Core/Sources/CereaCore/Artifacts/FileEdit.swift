#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What holds the changes of a file while it is edited, such as a PDF with its marks. The app's
/// view library does the drawing; this is what a save needs of it.
@MainActor
public protocol FileEditContent: AnyObject {
    /// Equal strings, equal changes.
    var changes: String { get }
    /// Ends what is still being typed.
    func commit()
    /// The whole file with the changes; nil when it cannot be written.
    func bytes() -> Data?
    /// Whether `bytes`, read again, still hold all the file holds.
    func keeps(_ bytes: Data) -> Bool
}

extension FileEditContent {
    public func keeps(_ bytes: Data) -> Bool { true }
}

/// A change of one file of a chat while it is made. Saving makes a new version and never
/// overwrites one; what could not be saved stays here.
@MainActor
@Observable
public final class FileEdit {
    public struct Target: Equatable, Sendable {
        public var conversation: String
        public var fileID: String
        public var versionID: String
        public var contentKey: String
        public var name: String
        public init(conversation: String, fileID: String, versionID: String, contentKey: String, name: String) {
            self.conversation = conversation; self.fileID = fileID; self.versionID = versionID
            self.contentKey = contentKey; self.name = name
        }
    }

    public enum Problem: Equatable, Sendable {
        case offline, signedOut, tooLarge, busy, full, baseMissing, unwritable
        /// Writing the file would lose something in it, so nothing was sent.
        case wouldLose
        /// The assistant is working on the file.
        case locked
        /// Refused; the server's words, when it has some.
        case conflict(String)
        case other(String)
    }

    public enum State: Equatable, Sendable {
        case editing, saving
        case failed(Problem)
    }

    public enum Saved: Equatable, Sendable {
        /// `superseded`: a newer version arrived meanwhile, and is kept too.
        case saved(superseded: Bool)
        case unchanged
    }

    /// The version the changes start from: after a save, the one it made.
    public private(set) var target: Target
    public private(set) var state = State.editing
    public private(set) var saved: Saved?
    /// How often a save made a version.
    public private(set) var versions = 0
    /// As of the last look. `unsaved` asks the content.
    public private(set) var dirty = false
    /// The end of the branch shown.
    @ObservationIgnored public var leaf: String
    @ObservationIgnored public let content: any FileEditContent
    /// Called after a version was made: the chat is read again.
    @ObservationIgnored public var changed: () -> Void = {}
    /// Known once a save was refused because the chat itself is deleted: nothing of it can be saved.
    @ObservationIgnored public private(set) var chatDeleted = false
    @ObservationIgnored private var baseline: String
    @ObservationIgnored private var context: PageContext?
    @ObservationIgnored private var sending: Task<Bool, Never>?
    /// The bytes of the last try and its name: sent again, it saves nothing twice.
    @ObservationIgnored private var attempt: (changes: String, bytes: Data, request: String)?
    @ObservationIgnored private var ended = false

    public init(_ context: PageContext, target: Target, leaf: String, content: any FileEditContent) {
        self.context = context; self.target = target; self.leaf = leaf; self.content = content
        baseline = content.changes
    }

    /// For sample screens: it saves nothing.
    public init(sample target: Target, content: any FileEditContent, state: State = .editing) {
        context = nil; self.target = target; leaf = ""; self.content = content
        baseline = content.changes
        self.state = state
    }

    public var unsaved: Bool { !ended && content.changes != baseline }

    /// Looks whether something changed. Called while the file is on screen.
    public func look() {
        let now = unsaved
        if now != dirty { dirty = now }
        if now, saved != nil { saved = nil }
    }

    /// The file with the changes, also those of a save that failed, for saving it on this computer.
    public func copy() -> Data? {
        content.commit()
        if let attempt, attempt.changes == content.changes { return attempt.bytes }
        return content.bytes()
    }

    /// Another sign-in of the same account.
    public func rebind(_ context: PageContext) {
        if self.context?.closed == true { self.context = context }
    }

    /// Throws the changes away.
    public func discard() {
        ended = true
        dirty = false
        attempt = nil
    }

    /// Waits for a save under way; it starts none.
    public func finishSaving() async {
        while let running = sending { _ = await running.value }
    }

    /// True when there is nothing left unsaved. A save under way is waited for first.
    @discardableResult
    public func save() async -> Bool {
        while let running = sending {
            await withTaskCancellationHandler { _ = await running.value } onCancel: { running.cancel() }
            if Task.isCancelled { return !unsaved }
        }
        guard !ended else { return true }
        content.commit()
        let changes = content.changes
        guard changes != baseline else {
            dirty = false
            saved = .unchanged
            state = .editing
            return true
        }
        guard context != nil else { return false }
        let task = Task { () -> Bool in
            defer { sending = nil }
            return await send(changes)
        }
        sending = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func send(_ changes: String) async -> Bool {
        guard let context, !context.closed else {
            state = .failed(.signedOut)
            return false
        }
        state = .saving
        saved = nil
        if attempt?.changes != changes {
            guard let bytes = content.bytes() else {
                state = .failed(.unwritable)
                return false
            }
            guard content.keeps(bytes) else {
                state = .failed(.wouldLose)
                return false
            }
            attempt = (changes, bytes, UUID().uuidString.lowercased())
        }
        guard let attempt else { return false }
        let client = context.client, target = target, leaf = leaf
        // In the app's own downloads folder, which is emptied at sign-out and at the next start.
        let folder = context.scratch.appendingPathComponent("edit-" + attempt.request)
        let name = (target.name as NSString).lastPathComponent
        let file = folder.appendingPathComponent(ChatEngine.fileName(name))
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            // Off the main actor: a PDF can be large.
            let bytes = attempt.bytes
            try await Task.detached {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try bytes.write(to: file)
            }.value
        } catch {
            state = .failed(.unwritable)
            return false
        }
        do {
            let upload = try await client.upload(file: file, name: name, type: "application/pdf")
            let answer = try await client.createFileVersion(
                conversation: target.conversation, file: target.fileID, upload: upload.id,
                baseVersion: target.versionID, baseContentKey: target.contentKey, leaf: leaf, request: attempt.request)
            guard !context.closed else { state = .failed(.signedOut); return false }
            baseline = changes
            self.attempt = nil
            self.target.versionID = answer.version.id
            self.target.contentKey = answer.version.contentKey
            self.target.fileID = answer.fileId
            versions += 1
            saved = answer.unchanged == true ? .unchanged : .saved(superseded: answer.supersededVersionId != nil)
            state = .editing
            look()
            changed()
            return !unsaved
        } catch {
            guard !context.closed else { state = .failed(.signedOut); return false }
            state = .failed(await problem(error, context))
            if Self.saysGone(error) {
                do { _ = try await client.conversation(target.conversation) } catch { chatDeleted = Self.saysGone(error) }
            }
            look()
            return false
        }
    }

    /// The name under which the chat lists the version a save made, once it does. An attached file
    /// is then shown as that file, which may be named without the attachment's folder.
    public func listed(in items: ChatItems) -> String? {
        guard versions > 0 else { return nil }
        return items.files.first { file in
            file.versions.contains { $0.fileID == target.fileID && $0.versionID == target.versionID }
        }?.name
    }

    /// The panel shows the file under this name from now on.
    public func listedAs(_ name: String) { target.name = name }

    private func problem(_ error: any Error, _ context: PageContext) async -> Problem {
        if let error = error as? APIError {
            switch error.code.raw {
            case "file_locked": return .locked
            case "file_too_large", "body_too_large": return .tooLarge
            case "rate_limited", "too_many_uploads": return .busy
            case "limit_reached": return .full
            case "not_found", "gone": return .baseMissing
            case "conflict": return .conflict(error.named ? error.detail : "")
            case "unauthenticated", "invalid_token", "reauth_required": return .signedOut
            default: break
            }
            if error.status == 413 { return .tooLarge }
        }
        // The words of the failure, as everywhere else.
        if case .failure(let problem)? = await context.attempt({ () -> Bool in throw error }) {
            switch problem {
            case .offline: return .offline
            case .signedOut: return .signedOut
            case .server(let words): return .other(words)
            default: break
            }
        }
        return .other((error as? APIError)?.detail ?? "")
    }

    private static func saysGone(_ error: any Error) -> Bool {
        guard let error = error as? APIError, error.named else { return false }
        return error.code.known == .not_found || error.code.known == .gone
    }

    /// Whether this version of a file may be edited: the newest one, kept and not withheld. The
    /// version itself, or why not.
    public static func editable(_ file: ConversationFile, version: String) -> Result<FileVersion, Refusal> {
        guard let found = file.versions.first(where: { $0.id == version }), found.available != false,
              found.withheld == nil else { return .failure(.gone) }
        guard file.currentVersionId == nil || file.currentVersionId == version else { return .failure(.newer) }
        return .success(found)
    }

    public enum Refusal: Error, Equatable, Sendable { case gone, newer }
}

/// The one rule of the web interface on whether a PDF holds a digital signature: a filled
/// `/ByteRange [0 b c d]` whose spans lie in the file. Such a file is only read, as editing it
/// would break the signature.
public enum PDFSignature {
    public static func isSigned(_ data: Data) -> Bool {
        // In place: no copy of a large file.
        data.withUnsafeBytes { isSigned($0) }
    }

    /// The file read and looked at off the main actor.
    public static func load(_ url: URL) async -> (data: Data, signed: Bool)? {
        await Task.detached {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return (data: data, signed: isSigned(data))
        }.value
    }

    private static func isSigned(_ bytes: UnsafeRawBufferPointer) -> Bool {
        let word = Array("/ByteRange".utf8)
        var seen = 0, at = 0
        while at + word.count <= bytes.count, seen < 1000 {
            guard bytes[at] == word[0], bytes[at..<at + word.count].elementsEqual(word) else { at += 1; continue }
            seen += 1
            if filled(bytes, from: at + word.count, limit: min(bytes.count, at + 200)) { return true }
            at += word.count
        }
        return false
    }

    private static func filled(_ bytes: UnsafeRawBufferPointer, from: Int, limit: Int) -> Bool {
        var at = from
        let spaces: Set<UInt8> = [0x20, 0x09, 0x0a, 0x0c, 0x0d]
        func skip() -> Int {
            var count = 0
            while at < limit, spaces.contains(bytes[at]) { at += 1; count += 1 }
            return count
        }
        func take(_ byte: UInt8) -> Bool {
            guard at < limit, bytes[at] == byte else { return false }
            at += 1
            return true
        }
        func number() -> Int? {
            var value = 0, digits = 0
            while at < limit, bytes[at] >= 0x30, bytes[at] <= 0x39 {
                digits += 1
                guard digits <= 12 else { return nil }
                value = value * 10 + Int(bytes[at] - 0x30)
                at += 1
            }
            return digits > 0 ? value : nil
        }
        _ = skip()
        guard take(UInt8(ascii: "[")) else { return false }
        _ = skip()
        guard take(UInt8(ascii: "0")), skip() > 0, let first = number(), skip() > 0, let second = number(),
              skip() > 0, let length = number() else { return false }
        _ = skip()
        guard take(UInt8(ascii: "]")) else { return false }
        return first < second && second + length <= bytes.count
    }
}

/// Undo and redo of steps that can be applied and taken back.
public struct EditHistory<Step> {
    private var done: [Step] = []
    private var undone: [Step] = []
    public init() {}
    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }
    /// The step `undo` would take back.
    public var last: Step? { done.last }
    /// A new step ends what could be redone.
    public mutating func record(_ step: Step) {
        done.append(step)
        undone = []
    }
    public mutating func undo() -> Step? {
        guard let step = done.popLast() else { return nil }
        undone.append(step)
        return step
    }
    public mutating func redo() -> Step? {
        guard let step = undone.popLast() else { return nil }
        done.append(step)
        return step
    }
}
#endif
