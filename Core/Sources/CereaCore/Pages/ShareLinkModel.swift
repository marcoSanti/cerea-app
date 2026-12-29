#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What a public link can be made to: one version of an artifact or of a file the model made, or a
/// file a coding agent showed. An attached file cannot be shared.
public struct ShareTarget: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// `latest`: the newest version of the chat, to say when a link is behind it. `message` and
        /// `latestMessage`: those the two versions are counted from.
        case artifact(conversation: String, identifier: String, version: Int, latest: Int,
                      message: String? = nil, latestMessage: String? = nil)
        case file(conversation: String, name: String, fileID: String, versionID: String)
        case agent(artifactID: String, versionID: String, type: String?)
    }
    public var source: Source
    public var title: String

    public init(_ source: Source, title: String) {
        self.source = source
        self.title = title
    }

    var body: [String: JSONValue] {
        switch source {
        case .artifact(let chat, let identifier, let version, _, let message, _):
            ["kind": .string("artifact"), "conversationId": .string(chat), "identifier": .string(identifier),
             "version": .int(version)]
                .merging(message.map { ["messageId": .string($0)] } ?? [:]) { first, _ in first }
        case .file(let chat, _, let fileID, let versionID):
            ["kind": .string("file"), "conversationId": .string(chat), "fileId": .string(fileID), "versionId": .string(versionID)]
        case .agent(let artifactID, let versionID, let type):
            ["kind": .string("agent"), "artifactId": .string(artifactID), "versionId": .string(versionID)]
                .merging(type.map { ["type": .string($0)] } ?? [:]) { first, _ in first }
        }
    }

    /// The live link to this artifact, whatever version it shows.
    func matches(_ link: SharedLink) -> Bool {
        guard link.status == "active" else { return false }
        switch source {
        case .artifact(let chat, let identifier, _, _, _, _):
            return link.source != "agent" && link.conversationId == chat && link.artifactId == identifier
        case .file(let chat, let name, _, _):
            return link.source != "agent" && link.conversationId == chat && link.artifactId == name
        case .agent(let artifactID, _, _):
            return link.source == "agent" && link.artifactId == artifactID
        }
    }
}

/// The dialog "Share link": make, change and revoke the link to one artifact, as the web's
/// ShareArtifactDialog. The address is known only when a link is made or given a new one.
@MainActor
@Observable
public final class ShareLinkModel: Identifiable {
    public enum Note: Equatable, Sendable { case revoked, replaced, updated, exists }
    /// The periods offered; nil is no expiry.
    public static let expiries: [Int?] = [7, 30, 90, nil]

    public let target: ShareTarget
    public private(set) var phase = ListPhase.loading
    public private(set) var existing: SharedLink?
    /// The address, until the dialog is closed.
    public private(set) var address: URL?
    public private(set) var audience = "signed_in"
    /// For a link still to be made.
    public private(set) var expiry: Int? = 30
    public private(set) var enabled = true
    public private(set) var busy = false
    public private(set) var problem: LiveProblem?
    public private(set) var note: Note?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var fixed = false

    public init(_ context: PageContext, target: ShareTarget) {
        self.context = context
        self.target = target
    }

    /// Who the link is for, as it is or as it will be made.
    public var shownAudience: String { existing?.audience ?? audience }

    /// The period to show as chosen: of an existing link, the nearest one still ahead.
    public func shownExpiry(now: Date = Date()) -> Int? {
        guard let existing else { return expiry }
        guard let ends = existing.expiresAt.flatMap(parseDate) else { return nil }
        let days = ends.timeIntervalSince(now) / 86_400
        return days <= 7 ? 7 : days <= 30 ? 30 : 90
    }

    /// The version the link shows, when it is not the one the dialog was opened on. Known only for a
    /// text of a chat: the server names no version for the others.
    public var otherVersion: Int? {
        guard case .artifact(_, _, let shown, _, _, _) = target.source, let linked = existing?.version,
              linked != shown else { return nil }
        return linked
    }

    /// Whether the link shows an older version than the one here. A file's link does not say.
    public var behind: Bool {
        guard let existing else { return false }
        switch target.source {
        case .artifact(_, _, _, let latest, _, _): return existing.version.map { $0 < latest } ?? false
        case .file, .agent: return true
        }
    }

    public func load() async {
        guard !fixed else { return }
        if case .failed = phase { phase = .loading }
        let client = context.client
        switch await context.attempt({ try await client.sharedLinks() }) {
        case .success(let found):
            existing = found.items.first(where: target.matches)
            enabled = found.enabled ?? true
            phase = .loaded
        case .failure(let refused): phase = .failed(refused)
        case nil: break
        }
    }

    public func create() async {
        guard existing == nil, enabled else { return }
        let body = target.body, audience = audience, expiry = expiry
        await run { client in try await client.createSharedLink(body, audience: audience, expiryDays: expiry) }
        // Made elsewhere meanwhile: the dialog then manages that one.
        if existing == nil, problem != nil {
            await load()
            if existing != nil { problem = nil; note = .exists }
        }
    }

    /// A new audience is a new address.
    public func setAudience(_ value: String) async {
        guard let link = existing else { audience = value; return }
        guard value != link.audience else { return }
        await run { try await $0.updateSharedLink(link.id, audience: value) }
    }

    public func setExpiry(_ days: Int?) async {
        guard let link = existing else { expiry = days; return }
        await run { try await $0.updateSharedLink(link.id, expiryDays: .some(days)) }
    }

    public func updateToLatest() async {
        guard let link = existing, behind else { return }
        var message: String? = nil
        if case .artifact(_, _, _, _, _, let latest) = target.source { message = latest }
        await run(then: .updated) { [message] in
            try await $0.updateSharedLink(link.id, toLatest: true, latestMessage: message)
        }
    }

    public func replace() async {
        guard let link = existing else { return }
        await run(then: .replaced) { try await $0.updateSharedLink(link.id, rotate: true) }
    }

    public func revoke() async {
        guard let link = existing, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        note = nil
        let client = context.client
        switch await context.attempt({ try await client.revokeSharedLink(link.id) }) {
        case .success:
            existing = nil
            address = nil
            note = .revoked
        case .failure(let refused): problem = refused
        case nil: break
        }
    }

    /// Changing a link to an agent's file asks for a sign-in of the last days: the browser is opened
    /// for it once.
    private func run(then done: Note? = nil, _ call: @escaping @Sendable (CereaClient) async throws -> SharedLinkResult) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        note = nil
        let client = context.client
        var made: SharedLinkResult?
        switch await context.attemptSignedIn({ made = try await call(client) }) {
        case .done:
            guard let made else { return }
            existing = made.share
            // May be a path on the server's address.
            if let url = made.url { address = URL(string: url, relativeTo: context.serverAddress)?.absoluteURL }
            note = done
        case .failed(let refused): problem = refused
        case .cancelled: break
        }
    }

    #if DEBUG
    public func fill(existing: SharedLink? = nil, address: URL? = nil, audience: String = "signed_in") {
        fixed = true
        phase = .loaded
        self.existing = existing
        self.address = address
        self.audience = audience
    }
    #endif
}
#endif
