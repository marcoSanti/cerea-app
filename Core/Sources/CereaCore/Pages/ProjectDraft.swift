#if os(macOS) || os(Linux)
import Foundation

/// The fields of a project that are typed or switched and saved together.
public struct ProjectDraft: Equatable, Sendable {
    public var name = ""
    public var description = ""
    public var instructions = ""
    public var indexPastChats = false
    public var retrievalLimit = 6
    public var webSearch = true

    public static let maxName = 128
    public static let maxDescription = 500
    public static let maxInstructions = 20_000
    public static let limits = 1...20

    public init(webSearch: Bool = true) { self.webSearch = webSearch }

    public init(_ project: ProjectDetail, webSearchDefault: Bool) {
        name = project.name
        description = project.description ?? ""
        instructions = project.instructions ?? ""
        indexPastChats = project.indexPastChats ?? false
        retrievalLimit = project.retrievalLimit ?? 6
        webSearch = project.defaultWebSearch ?? webSearchDefault
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What the server would refuse, or nil.
    public var tooLong: Int? {
        // The server counts UTF-16 units.
        if trimmedName.utf16.count > Self.maxName { return Self.maxName }
        if trimmedDescription.utf16.count > Self.maxDescription { return Self.maxDescription }
        if instructions.utf16.count > Self.maxInstructions { return Self.maxInstructions }
        return nil
    }

    public var valid: Bool { !trimmedName.isEmpty && tooLong == nil }

    /// What differs from `saved`; everything when there is nothing saved yet.
    public func patch(since saved: ProjectDraft?) -> ProjectPatch {
        var patch = ProjectPatch()
        if saved?.trimmedName != trimmedName { patch.setName(trimmedName) }
        if saved?.trimmedDescription != trimmedDescription { patch.setDescription(trimmedDescription) }
        if saved?.instructions != instructions { patch.setInstructions(instructions) }
        if saved?.indexPastChats != indexPastChats { patch.setIndexPastChats(indexPastChats) }
        if saved?.retrievalLimit != retrievalLimit { patch.setRetrievalLimit(retrievalLimit) }
        if saved?.webSearch != webSearch { patch.setDefaultWebSearch(webSearch) }
        return patch
    }

    /// The server's fields changed from `old` to `new`: those not edited here follow.
    public mutating func follow(_ new: ProjectDraft, from old: ProjectDraft) {
        if name == old.name { name = new.name }
        if description == old.description { description = new.description }
        if instructions == old.instructions { instructions = new.instructions }
        if indexPastChats == old.indexPastChats { indexPastChats = new.indexPastChats }
        if retrievalLimit == old.retrievalLimit { retrievalLimit = new.retrievalLimit }
        if webSearch == old.webSearch { webSearch = new.webSearch }
    }
}
#endif
