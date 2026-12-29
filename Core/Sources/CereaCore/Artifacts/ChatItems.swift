import Foundation

/// One version of a file a run or a tool made.
public struct MadeVersion: Equatable, Sendable, Identifiable {
    /// The version's id, or a stand-in when the file was not kept.
    public var id: String
    public var fileID: String?
    public var versionID: String?
    public var size: Int?
    public var messageID: String
    /// False when the server does not hold the content.
    public var kept = true
    public var withheld = false
    /// How often it was written: a reply that writes a file again keeps the version's id, so this
    /// is what tells that its content changed.
    public var writes = 1
}

public struct MadeFile: Equatable, Sendable, Identifiable {
    public var name: String
    public var versions: [MadeVersion]
    public var id: String { name }
    public var latest: MadeVersion { versions[versions.count - 1] }
}

/// One thing the panel can show.
public enum ChatItem: Hashable, Sendable {
    case artifact(String)
    case file(String)
}

/// Everything a branch of a chat holds besides its words: what the cards, the panel, "In this chat"
/// and saving use. As the web's `paneItems.ts` orders it: by the message each first appeared in,
/// and there artifacts before files.
public struct ChatItems: Equatable, Sendable {
    public var artifacts = ArtifactFold()
    public private(set) var files: [MadeFile] = []
    /// In order.
    public private(set) var order: [ChatItem] = []
    /// Experiment dashboards, in the order they were printed. They open in the browser.
    public private(set) var dashboards: [Dashboard] = []
    /// When each message was made, for the dates of what it holds.
    private var made: [String: String] = [:]
    /// False while earlier messages of the branch are not loaded: versions may then be missing.
    public var whole: Bool {
        get { artifacts.whole }
        set { artifacts.whole = newValue }
    }
    /// Identifiers that other branches of the chat hold too.
    public var elsewhere: Set<String> = []
    /// The server counts an artifact's versions on the branch it is asked about. An older one counts
    /// them over all branches, so for what other branches hold its numbers are not these.
    public var countsByBranch = false
    /// Replies being written now, or on their way, on any branch.
    public var writing: Set<String> = []
    /// Unfinished replies that wait for an answer or a time, which can take days.
    public var resting: Set<String> = []
    /// Messages of the chat, of any branch, are not loaded yet: what other branches hold is not known.
    public var unread = false
    public init() {}

    /// The newest version of an artifact, when it builds on a deleted one and the server may be asked
    /// for its whole text. The server folds every branch into that answer, and an update there can
    /// land on another identifier than its own: only where no other branch holds any artifact or hand
    /// edit, nothing is being written and the version's own reply is not resting. While the chat is `unread` that is not known: it is read
    /// whole before the text is asked for.
    public func wholeKey(_ identifier: String) -> ArtifactWholeKey? {
        guard elsewhere.isEmpty, writing.isEmpty, let latest = artifact(identifier)?.latest, latest.partial,
              latest.complete, !latest.deleted, !resting.contains(latest.messageID) else { return nil }
        return ArtifactWholeKey(identifier: identifier, number: latest.number, messageID: latest.messageID)
    }

    /// A card's change that fits none of the loaded versions, while earlier messages may hold its base.
    public func awaitsHistory(_ version: Int) -> Bool { version == -1 && !whole }

    /// Whether the server can be asked for a version of this artifact by its number.
    public func numbersMatch(_ identifier: String) -> Bool {
        whole && (countsByBranch || !elsewhere.contains(identifier))
    }

    /// The artifacts the messages off `path` write or hold edits of.
    public static func identifiers(in messages: some Sequence<Message>, outside path: Set<String>) -> Set<String> {
        var found: Set<String> = []
        for message in messages where message.role.known == .assistant {
            let off = !path.contains(message.id)
            if off {
                for part in message.parts where part.type.known == .artifact { found.insert(part.identifier ?? part.id) }
            }
            // An edit of another branch can be kept on an answer the two share.
            for edit in message.artifactEdits where off || edit.branchId.map({ !path.contains($0) }) == true {
                found.insert(edit.identifier)
            }
        }
        return found
    }

    public func artifact(_ identifier: String) -> Artifact? { artifacts.artifact(identifier) }
    public func file(_ name: String) -> MadeFile? { files.first { $0.name == name } }

    /// When the newest version of an item was made.
    public func date(of item: ChatItem) -> Date? {
        let message: String? = switch item {
        case .artifact(let identifier): artifact(identifier)?.latest.messageID
        case .file(let name): file(name)?.latest.messageID
        }
        return message.flatMap { made[$0] }.flatMap(parseDate)
    }

    /// The size of the newest version: of a document its text, of a file as far as it was said.
    public func size(of item: ChatItem) -> Int? {
        switch item {
        case .artifact(let identifier): artifact(identifier).flatMap { $0.latest.deleted || $0.latest.partial ? nil : $0.latest.content.utf8.count }
        case .file(let name): file(name)?.latest.size
        }
    }

    /// Applies one message and says which version each of its artifact parts is.
    @discardableResult
    public mutating func apply(_ message: Message) -> [String: ArtifactRef] {
        made[message.id] = message.createdAt
        for dashboard in Dashboard.of(message) where !dashboards.contains(where: { $0.id == dashboard.id }) {
            dashboards.append(dashboard)
        }
        let before = artifacts.artifacts.count
        let refs = artifacts.apply(message)
        order += artifacts.artifacts.dropFirst(before).map { ChatItem.artifact($0.identifier) }
        guard message.role.known == .assistant else { return refs }
        for update in message.updates {
            if let run = update.codeExecution {
                for file in run.files where !file.name.isEmpty {
                    add(file.name, MadeVersion(id: file.versionId ?? "made/\(message.id)/\(file.name)", fileID: file.fileId,
                                               versionID: file.versionId, size: file.size, messageID: message.id,
                                               kept: file.uploaded != false), oneVersion: message.oneVersionPerTurn == true)
                }
            }
            if let file = update.file, !file.name.isEmpty {
                add(file.name, MadeVersion(id: file.versionId ?? "made/\(message.id)/\(file.name)", fileID: file.fileId,
                                           versionID: file.versionId, messageID: message.id,
                                           withheld: file.withheld != nil), oneVersion: message.oneVersionPerTurn == true)
            }
        }
        for file in message.files where !file.name.isEmpty && file.fileId != nil && self.file(file.name) == nil {
            add(file.name, MadeVersion(id: file.versionId ?? "made/\(message.id)/\(file.name)", fileID: file.fileId,
                                       versionID: file.versionId, size: file.size, messageID: message.id,
                                       kept: file.available != false, withheld: file.withheld != nil), oneVersion: false)
        }
        return refs
    }

    /// A draft's version: shown, and listed, while it is written.
    @discardableResult
    public mutating func apply(draft: ArtifactDraftUpdate, of message: Message) -> ArtifactRef? {
        let before = artifacts.artifacts.count
        let ref = artifacts.apply(draft: draft, of: message)
        order += artifacts.artifacts.dropFirst(before).map { ChatItem.artifact($0.identifier) }
        return ref
    }

    /// Writing a name again adds a version. The same version again, or (by the reply's rule) a
    /// second write of the same reply, replaces what that version was.
    private mutating func add(_ name: String, _ version: MadeVersion, oneVersion: Bool) {
        guard let i = files.firstIndex(where: { $0.name == name }) else {
            files.append(MadeFile(name: name, versions: [version]))
            order.append(ChatItem.file(name))
            return
        }
        let last = files[i].latest
        if last.id == version.id || (oneVersion && last.messageID == version.messageID) {
            var new = version
            new.size = version.size ?? (last.id == version.id ? last.size : nil)
            new.writes = last.writes + 1
            files[i].versions[files[i].versions.count - 1] = new
        } else if !files[i].versions.contains(where: { $0.id == version.id }) {
            files[i].versions.append(version)
        }
    }
}

/// Where each hand edit shows in the chat: by the id of the message it follows. The web's
/// `userEditPlacements`: an edit is kept on the answer its version belongs to, but was made later.
public struct HandEditCard: Equatable, Sendable {
    public var messageID: String
    public var edit: ArtifactHandEdit
}

public func handEditPlacements(_ messages: [Message]) -> [String: [HandEditCard]] {
    var placed: [String: [HandEditCard]] = [:]
    for (index, host) in messages.enumerated() where host.role.known == .assistant {
        for edit in host.artifactEdits {
            var anchor = host.id
            if let at = parseDate(edit.at) {
                for next in messages.dropFirst(index + 1) {
                    let sent = parseDate(next.createdAt)
                    if edit.beforeAssistant == true && next.role.known != .user { continue }
                    guard let sent, sent <= at else { break }
                    anchor = next.id
                }
            }
            placed[anchor, default: []].append(HandEditCard(messageID: host.id, edit: edit))
        }
    }
    return placed
}
