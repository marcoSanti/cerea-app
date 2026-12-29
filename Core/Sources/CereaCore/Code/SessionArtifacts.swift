#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A file a session showed, with the copies the server kept of it, oldest or newest as it lists them.
public struct CodeAgentArtifact: Decodable, Equatable, Sendable, Identifiable {
    public struct Version: Decodable, Equatable, Sendable, Identifiable {
        public var id: String
        public var size: Int
        public var type: String?
        public var createdAt: String?
        public var changedSinceShown: Bool?
        /// `agent`, or `user` for an edit written back.
        public var author: String?
        /// The `show_user` calls this copy stands for.
        public var callIds: [String]?
        public var callId: String?
        public var revision: String?
        /// The files kept with a page, beside the main one.
        public var files: [Extra]?
    }
    public struct Extra: Decodable, Equatable, Sendable {
        public var path: String
        public var size: Int
    }
    public var id: String
    public var path: String
    public var versions: [Version]

    public var name: String { String(path.split(separator: "/").last ?? Substring(path)) }
    /// The newest copy; the server's times sort as text.
    public var latest: Version? { versions.max { ($0.createdAt ?? "") < ($1.createdAt ?? "") } }
}

struct CodeAgentArtifacts: Decodable, Sendable {
    var items: [CodeAgentArtifact]
    var nextCursor: String?
}

/// The files a session showed. They are kept by the server, so they can be had with the computer off.
@MainActor
@Observable
public final class SessionArtifactsModel {
    public private(set) var items: [CodeAgentArtifact] = []
    public private(set) var next: String?
    public private(set) var phase = CodePhase.loading
    public private(set) var saving: Set<String> = []
    public private(set) var problem: CodeProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let ref: AgentRef

    /// The largest file read into the app to be looked at.
    public static let previewLimit = 8 << 20
    public static func canPreview(_ artifact: CodeAgentArtifact) -> Bool {
        (artifact.latest?.size ?? 0) <= previewLimit
    }

    public init(_ context: PageContext, ref: AgentRef) { self.context = context; self.ref = ref }

    public func load() async {
        let client = context.client, ref = ref
        switch await context.code({ try await client.agentArtifacts(ref, cursor: nil) }) {
        case .success(let found): items = found.items; next = found.nextCursor; phase = .ready; problem = nil
        case .failure(let failed): if items.isEmpty { phase = .failed(failed) } else { problem = failed }
        case nil: return
        }
    }

    public func more() async {
        guard let cursor = next else { return }
        next = nil
        let client = context.client, ref = ref
        switch await context.code({ try await client.agentArtifacts(ref, cursor: cursor) }) {
        case .success(let found):
            items += found.items.filter { new in !items.contains { $0.id == new.id } }
            next = found.nextCursor
        case .failure(let failed): next = cursor; problem = failed
        case nil: return
        }
    }

    /// The newest copy of a file, written to `url`.
    public func save(_ artifact: CodeAgentArtifact, to url: URL) async -> CodeProblem? {
        guard let version = artifact.latest, saving.insert(artifact.id).inserted else { return nil }
        defer { saving.remove(artifact.id) }
        let client = context.client, id = artifact.id, mark = context.marking
        switch await context.code({
            try await client.downloadAgentArtifact(id: id, version: version.id, to: url, mark: mark)
        }) {
        case .failure(let failed): return failed
        default: return nil
        }
    }
}
#endif
