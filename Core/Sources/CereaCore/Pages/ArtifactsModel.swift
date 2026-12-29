#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What the model made in the chats of one project, or of none: searched by name, saved, pruned.
@MainActor
@Observable
public final class ArtifactsModel {
    /// What deleting older versions did to the row it was asked for.
    public struct Pruned: Equatable, Sendable {
        public var id: String
        public var deleted: Int
        public var keptShared: Int
    }

    public let projectID: String?
    /// What is typed; `search` makes it what the list is filtered by.
    public var input = ""
    public private(set) var query = ""
    public private(set) var list: ListModel<ArtifactItem>
    public private(set) var pruned: Pruned?
    /// The row being saved or pruned.
    public private(set) var working: String?
    public var problem: LiveProblem?

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var fixed = false

    public init(_ context: PageContext, projectID: String?) {
        self.context = context
        self.projectID = projectID
        list = Self.list(context, projectID, "")
    }

    private static func list(_ context: PageContext, _ project: String?, _ words: String) -> ListModel<ArtifactItem> {
        let client = context.client
        return ListModel(context) { try await client.artifacts(projectID: project, search: words, cursor: $0) }
    }

    public func load() async {
        guard !fixed else { return }
        await list.load()
    }

    /// The rows of the earlier words stay until those of the new ones are there.
    public func search() async {
        let words = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != query, !fixed else { return }
        query = words
        let next = Self.list(context, projectID, words)
        await next.load()
        if words == query { list = next }
    }

    /// The file, downloaded into the app's own folder and marked as from the internet.
    public func fetch(_ item: ArtifactItem) async -> URL? {
        guard item.savable, working == nil else { return nil }
        working = item.id
        defer { working = nil }
        problem = nil
        let client = context.client
        let folder = item.file?.versionID ?? item.agent.map { $0.artifactId + "-" + (item.versionId ?? "") }
            ?? "\(item.conversationId ?? "")-\(item.identifier)"
        let result = await context.opened(item.fileName, in: folder) { destination in
            if let agent = item.agent, let version = item.versionId {
                // The copy the server keeps: the computer may be off.
                try await client.downloadAgentArtifact(id: agent.artifactId, version: version, to: destination)
            } else if let ref = item.file {
                try await client.download(ref, to: destination)
            } else {
                let data = try await client.artifactContent(conversation: item.conversationId ?? "",
                                                            identifier: item.identifier)
                try data.write(to: destination)
            }
        }
        switch result {
        case .success(let url): return url
        case .failure(let error): problem = error
        case nil: break
        }
        return nil
    }

    /// An agent's file is pruned on the web.
    public func canPrune(_ item: ArtifactItem) -> Bool {
        item.kind != "agent" && item.conversationId != nil && (item.versionCount ?? 1) > 1
    }

    public func prune(_ item: ArtifactItem) async {
        guard canPrune(item), let chat = item.conversationId, working == nil else { return }
        working = item.id
        defer { working = nil }
        problem = nil
        pruned = nil
        let answer = await context.attempt { [client = context.client] in
            try await client.deleteOlderArtifactVersions(conversation: chat, identifier: item.identifier)
        }
        switch answer {
        case .success(let result):
            pruned = Pruned(id: item.id, deleted: result.deleted, keptShared: result.keptShared)
            await list.load()
        case .failure(let error): problem = error
        case nil: break
        }
    }

    #if DEBUG
    public func fill(_ items: [ArtifactItem], words: String = "") {
        fixed = true
        input = words
        query = words
        list.fill(items)
    }
    #endif
}
#endif
