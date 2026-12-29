import Foundation

extension ChatItems {
    /// The item `offset` places from this one, as the panel's previous and next go.
    public func item(_ item: ChatItem, moved offset: Int) -> ChatItem? {
        guard let at = order.firstIndex(of: item), order.indices.contains(at + offset) else { return nil }
        return order[at + offset]
    }

    /// The last version of an artifact that is not deleted or being written, to edit on. None for one
    /// that another branch holds too: the server refuses every save there.
    public func editable(_ identifier: String) -> ArtifactVersion? {
        guard numbersMatch(identifier) else { return nil }
        return editableVersion(identifier)
    }

    /// It could be edited but for another branch of the chat.
    public func heldElsewhere(_ identifier: String) -> Bool {
        whole && !numbersMatch(identifier) && editableVersion(identifier) != nil
    }

    private func editableVersion(_ identifier: String) -> ArtifactVersion? {
        guard let latest = artifact(identifier)?.latest, latest.complete, !latest.deleted, !latest.partial,
              latest.type == .markdown || latest.type == .table else { return nil }
        return latest
    }
}

/// A new artifact version opens the panel when it starts to be written: once for each version, so
/// that one the user closed stays closed.
public struct AutoOpen: Sendable {
    private var seen: Set<String> = []
    public init() {}

    /// The artifact to open now. A version counts as seen also when opening is not `allowed`.
    public mutating func next(_ items: ChatItems, allowed: Bool) -> String? {
        var found: String? = nil
        for artifact in items.artifacts.artifacts where !artifact.versions.isEmpty && !artifact.latest.complete {
            // Counted within its reply: the number changes when earlier messages arrive.
            let message = artifact.latest.messageID
            let nth = artifact.versions.filter { $0.messageID == message }.count
            if seen.insert("\(artifact.identifier)#\(message)#\(nth)").inserted, allowed { found = artifact.identifier }
        }
        return found
    }
}

extension MadeVersion {
    /// As a file of a message, to open and save. Without ids, or gone, it can only be named.
    public func file(named name: String, conversation: String) -> LiveFile {
        var live = LiveFile(id: id, name: name, mime: FileKind.mime(of: name), size: size)
        live.withheld = withheld
        if let fileID, let versionID, kept, !withheld {
            live.ref = FileVersionRef(conversationID: conversation, fileID: fileID, versionID: versionID)
        }
        return live
    }
}

extension Artifact {
    /// One version of its own, for a card that is not one of a chat's items.
    public static func loose(kind: String, title: String, language: String?, content: String, complete: Bool) -> Artifact {
        Artifact(identifier: "", versions: [ArtifactVersion(type: .normalize(kind), title: title, language: language,
                                                            content: content, complete: complete, change: .create,
                                                            number: 1, messageID: "")])
    }
}

extension MadeFile {
    /// With what the server lists: its versions, in its order, and each one the messages name that
    /// the list does not have: before the next one the list has, or at the end.
    public func listed(by file: ConversationFile) -> MadeFile {
        guard !file.versions.isEmpty else { return self }
        let writes = Dictionary(versions.compactMap { v in v.versionID.map { ($0, v.writes) } }, uniquingKeysWith: max)
        var merged = file.versions.map { version in
            MadeVersion(id: version.id, fileID: file.id, versionID: version.id, size: version.size,
                        messageID: version.messageId ?? "", kept: version.available != false,
                        withheld: version.withheld != nil, writes: writes[version.id] ?? 1)
        }
        // Before the next one both know; what follows the last of those is the newest.
        var waiting: [MadeVersion] = []
        for version in versions {
            if let found = merged.firstIndex(where: { $0.id == version.versionID || $0.id == version.id }) {
                merged.insert(contentsOf: waiting, at: found)
                waiting = []
            } else {
                waiting.append(version)
            }
        }
        merged += waiting
        return MadeFile(name: name, versions: merged)
    }
}

extension LiveFile {
    /// For sample screens and files that only have a name.
    public init(named id: String, name: String, size: Int? = nil, ref: FileVersionRef? = nil) {
        self.init(id: id, name: name, mime: FileKind.mime(of: name), size: size)
        self.ref = ref
    }
}
