import Foundation

/// One version of an artifact. What the web's `collectArtifacts` builds, from the parts the API
/// gives instead of from the tags in the text.
public struct ArtifactVersion: Equatable, Sendable {
    public enum Change: Equatable, Sendable { case create, rewrite, update, edit }
    public var type: ArtifactKind
    public var title: String
    public var language: String? = nil
    public var content: String
    /// False while it is being written.
    public var complete = true
    /// The reply ended before the artifact did.
    public var interrupted = false
    public var change: Change
    /// Counts from 1.
    public var number: Int
    public var messageID: String
    /// A hand edit that counts only on a branch containing this message.
    public var branchID: String? = nil
    /// The message the server counts this version from, to name it when it is shared or exported.
    public var countedFrom: String { branchID ?? messageID }
    /// Replacements of an update whose old text was not found.
    public var failedPairs = 0
    /// A hand edit, not the assistant's.
    public var byUser = false
    public var beforeAssistant = false
    /// The user deleted it: it keeps its number and has no content.
    public var deleted = false
    /// Built on a deleted version, whose text the app does not get: what is here is not the whole.
    public var partial = false
    /// Who made a hand edit, so it is not applied twice.
    public var editID: String? = nil
    /// The last part that wrote it; nil for a hand edit and while a tool writes it.
    public var partID: String? = nil
    public var pick: ArtifactPick { ArtifactPick(messageID: messageID, madeBy: editID ?? partID) }
}

/// Names a version by the message and the operation that made it, to keep a chosen one: its number
/// changes when earlier messages arrive.
public struct ArtifactPick: Hashable, Sendable {
    public var messageID: String
    public var madeBy: String?
}

public struct Artifact: Equatable, Sendable, Identifiable {
    public var identifier: String
    public var versions: [ArtifactVersion]
    public var id: String { identifier }
    public var latest: ArtifactVersion { versions[versions.count - 1] }
    public func version(_ number: Int) -> ArtifactVersion? {
        number >= 1 && number <= versions.count ? versions[number - 1] : nil
    }
    public func version(_ pick: ArtifactPick) -> ArtifactVersion? { versions.last { $0.pick == pick } }
    /// The one picked; the latest for none, and for one that is not on the branch.
    public func shown(_ pick: ArtifactPick?) -> ArtifactVersion { pick.flatMap { version($0) } ?? latest }
    /// What to keep for the version of this number; nil, which follows the latest, for the latest.
    public func pick(_ number: Int) -> ArtifactPick? { number == versions.count ? nil : version(number)?.pick }
}

/// Where a card of the chat points. `version` is -1 when the change could not be linked to anything.
public struct ArtifactRef: Hashable, Sendable {
    public var identifier: String
    public var version: Int
}

/// Which version a whole text read from the server is of. With the message, so that the same number
/// on another branch is another one.
public struct ArtifactWholeKey: Hashable, Sendable {
    public var identifier: String
    public var number: Int
    public var messageID: String
    public init(identifier: String, number: Int, messageID: String) {
        self.identifier = identifier; self.number = number; self.messageID = messageID
    }
}

public struct ArtifactEditResult: Equatable, Sendable {
    public var content: String
    public var applied: Int
    public var failed: Int
}

public enum ArtifactText {
    private static func plainTypography(_ text: String) -> String {
        // All that is replaced begins with this byte in UTF-8: most texts have none of it.
        guard text.utf8.contains(0xE2) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2018, 0x2019, 0x201A, 0x201B, 0x2032: out.append("'")
            case 0x201C, 0x201D, 0x201E, 0x201F, 0x2033: out.append("\"")
            case 0x2010...0x2015, 0x2212: out.append("-")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// Exact first; then with any white space for white space and runs of `<` as one. Both sides
    /// with plain quotes and dashes. Every substitution is one for one, so places carry over.
    private static func find(_ needle: String, in content: String) -> NSRange? {
        let plain = plainTypography(content) as NSString
        let wanted = plainTypography(needle)
        let exact = plain.range(of: wanted, options: .literal)
        if exact.location != NSNotFound { return exact }
        let trimmed = wanted.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if trimmed.isEmpty { return nil }
        let collapsed = trimmed.replacingOccurrences(of: "<{2,}", with: "<", options: .regularExpression)
        // Split at white space, so that the escaping does not meet it.
        let words = collapsed.split(whereSeparator: { $0.isWhitespace || $0 == "\u{FEFF}" })
        let pattern = words.map { NSRegularExpression.escapedPattern(for: String($0)).replacingOccurrences(of: "<", with: "<+") }
            .joined(separator: "[\\s\\u000B\\uFEFF]+")
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: plain as String, range: NSRange(location: 0, length: plain.length)) else { return nil }
        return match.range
    }

    /// Replaces the first place of each old text. One that is not found is skipped and counted.
    public static func apply(_ edits: [(old: String, new: String)], to base: String) -> ArtifactEditResult {
        var out = ArtifactEditResult(content: base, applied: 0, failed: 0)
        for edit in edits {
            guard !edit.old.isEmpty, let range = find(edit.old, in: out.content) else { out.failed += 1; continue }
            out.content = (out.content as NSString).replacingCharacters(in: range, with: edit.new)
            out.applied += 1
        }
        return out
    }
}

/// The artifacts of a branch, folded message by message.
public struct ArtifactFold: Equatable, Sendable {
    /// In the order they were first written.
    public private(set) var artifacts: [Artifact] = []
    /// The messages of the branch shown that a hand edit counts from (`ArtifactHandEdit.branchId`):
    /// an edit that counts from any other message is left out.
    public var branchPoints: Set<String> = []
    /// False while earlier messages of the branch are not loaded.
    public var whole = true
    /// Texts read from the server for versions that build on a deleted one, of finished replies.
    public var wholes: [ArtifactWholeKey: String] = [:]
    public init() {}

    public func artifact(_ identifier: String) -> Artifact? { artifacts.first { $0.identifier == identifier } }
    private func index(_ identifier: String) -> Int? { artifacts.firstIndex { $0.identifier == identifier } }

    /// Applies the artifact parts and hand edits of an assistant's message, in order, and says for
    /// each part, by its id, which version it is. Other messages change nothing.
    @discardableResult
    public mutating func apply(_ message: Message) -> [String: ArtifactRef] {
        var refs: [String: ArtifactRef] = [:]
        guard message.role.known == .assistant else { return refs }
        for part in message.parts where part.type.known == .artifact {
            refs[part.id] = apply(part, of: message)
        }
        // After all parts: the text read is what the whole reply left.
        complete(of: message.id)
        for edit in message.artifactEdits { apply(edit, on: message.id) }
        return refs
    }

    private mutating func complete(of messageID: String) {
        guard !wholes.isEmpty else { return }
        for i in artifacts.indices {
            guard var latest = artifacts[i].versions.last, latest.partial, latest.messageID == messageID,
                  let text = wholes[ArtifactWholeKey(identifier: artifacts[i].identifier, number: latest.number,
                                                     messageID: messageID)] else { continue }
            latest.content = text
            latest.partial = false
            artifacts[i].versions[artifacts[i].versions.count - 1] = latest
        }
    }

    /// The version this reply already made, when all its writes make one.
    private func ownVersion(_ at: Int, _ message: Message) -> Bool {
        guard message.oneVersionPerTurn == true, let latest = artifacts[at].versions.last else { return false }
        return !latest.byUser && latest.messageID == message.id
    }

    private mutating func apply(_ part: MessagePart, of message: Message) -> ArtifactRef {
        let wanted = part.identifier ?? part.id
        let live = !part.complete && message.isUnfinished
        let interrupted = !part.complete && !live
        let deleted = part.deleted == true
        if part.operation?.known != .update {
            var at = index(wanted)
            if at == nil {
                artifacts.append(Artifact(identifier: wanted, versions: []))
                at = artifacts.count - 1
            }
            let i = at!
            let type = ArtifactKind.normalize(part.artifactType)
            let title = part.title.flatMap { $0.isEmpty ? nil : $0 } ?? wanted
            if ownVersion(i, message) {
                var own = artifacts[i].versions.removeLast()
                own.type = type; own.title = title; own.language = part.language
                own.content = deleted ? "" : part.text
                own.complete = !live; own.interrupted = interrupted
                own.change = own.change == .create ? .create : .rewrite
                own.partial = false
                if deleted { own.deleted = true }
                own.partID = part.id
                artifacts[i].versions.append(own)
            } else {
                let number = artifacts[i].versions.count + 1
                artifacts[i].versions.append(ArtifactVersion(
                    type: type, title: title, language: part.language, content: deleted ? "" : part.text, complete: !live,
                    interrupted: interrupted, change: number > 1 ? .rewrite : .create, number: number,
                    messageID: message.id, deleted: deleted, partID: part.id))
            }
            return ArtifactRef(identifier: wanted, version: artifacts[i].versions.count)
        }

        // An update. An unknown name is the same in another case, else the artifact written last: not
        // while earlier messages are missing, which may hold the one it names.
        var at = index(wanted)
        if at == nil, !artifacts.isEmpty {
            let normal = wanted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matches = artifacts.indices.filter {
                artifacts[$0].identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normal
            }
            at = matches.count == 1 ? matches[0] : whole ? artifacts.count - 1 : nil
        }
        guard let i = at, let base = artifacts[i].versions.last else { return ArtifactRef(identifier: wanted, version: -1) }
        let pairs = (part.edits ?? []).map { (old: $0.old, new: $0.new) }
        // Of a deleted part the changes are gone too.
        // Sent where the base is deleted: the text itself, so nothing is missing and nothing to match.
        // On another branch the same update can have a base that is there, such as a hand edit.
        let whole = !deleted && (base.deleted || base.partial) ? part.whole : nil
        let result = deleted ? ArtifactEditResult(content: "", applied: 0, failed: 0)
            : whole.map { ArtifactEditResult(content: $0, applied: pairs.count, failed: 0) }
                ?? ArtifactText.apply(pairs, to: base.content)
        let lost = whole == nil && (base.deleted || base.partial)
        let failed = deleted || lost || whole != nil ? 0 : max(result.failed, !live && pairs.isEmpty ? 1 : 0)
        let title = part.title.flatMap { $0.isEmpty ? nil : $0 } ?? base.title
        if ownVersion(i, message) {
            var own = artifacts[i].versions.removeLast()
            own.title = title
            own.content = result.content
            own.complete = !live; own.interrupted = interrupted
            own.failedPairs += failed
            if whole != nil { own.failedPairs = 0; own.partial = false }
            if deleted { own.deleted = true; own.content = "" }
            own.partID = part.id
            artifacts[i].versions.append(own)
        } else {
            artifacts[i].versions.append(ArtifactVersion(
                type: base.type, title: title, language: base.language, content: result.content, complete: !live,
                interrupted: interrupted, change: .update, number: artifacts[i].versions.count + 1, messageID: message.id,
                failedPairs: failed, deleted: deleted, partial: lost && !deleted, partID: part.id))
        }
        return ArtifactRef(identifier: artifacts[i].identifier, version: artifacts[i].versions.count)
    }

    /// A hand edit is a new version on the latest one's type and title. One of an artifact that
    /// is not there is ignored; the same edit is applied once.
    mutating func apply(_ edit: ArtifactHandEdit, on messageID: String) {
        if let from = edit.branchId, !branchPoints.contains(from) { return }
        guard let i = index(edit.identifier), let base = artifacts[i].versions.last else { return }
        let key = messageID + ":edit:" + edit.id
        guard !artifacts[i].versions.contains(where: { $0.editID == key }) else { return }
        artifacts[i].versions.append(ArtifactVersion(
            type: base.type, title: base.title, language: base.language, content: edit.content, change: .edit,
            number: artifacts[i].versions.count + 1, messageID: messageID, branchID: edit.branchId, byUser: true,
            beforeAssistant: edit.beforeAssistant == true, editID: key))
    }

    /// What a tool is still writing, as a version of its own until the message has the finished part.
    /// Only a whole new text can be shown; a change in the making leaves the latest as it is.
    @discardableResult
    public mutating func apply(draft: ArtifactDraftUpdate, of message: Message) -> ArtifactRef? {
        guard let identifier = draft.identifier, draft.command != "update",
              !message.parts.contains(where: { $0.type.known == .artifact && $0.identifier == identifier && $0.complete })
        else { return nil }
        let at = index(identifier) ?? {
            artifacts.append(Artifact(identifier: identifier, versions: []))
            return artifacts.count - 1
        }()
        let base = artifacts[at].versions.last
        // The part that is on its way already made the version.
        if base?.messageID == message.id && base?.complete == false { artifacts[at].versions.removeLast() }
        let number = artifacts[at].versions.count + 1
        artifacts[at].versions.append(ArtifactVersion(
            type: draft.artifactType.map(ArtifactKind.normalize) ?? base?.type ?? .code,
            title: draft.title ?? base?.title ?? identifier, language: base?.language, content: draft.content,
            complete: false, change: number > 1 ? .rewrite : .create, number: number, messageID: message.id))
        return ArtifactRef(identifier: identifier, version: number)
    }
}
