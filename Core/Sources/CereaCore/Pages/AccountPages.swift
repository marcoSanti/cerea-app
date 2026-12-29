#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The settings tab Usage: quotas, spending and the group that pays.
@MainActor
@Observable
public final class UsagePageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var sections: [UsageReport.Section] = []
    public private(set) var groups: [BillingAccount] = []
    @ObservationIgnored public let context: PageContext
    public var settings: SettingsStore { context.userSettings }

    public init(_ context: PageContext) { self.context = context }

    public func load() async {
        if case .failed = phase { phase = .loading }
        if settings.settings == nil { Task { await settings.load() } }
        let client = context.client, context = context
        if case .success(let found)? = await context.attempt({ try await context.all { try await client.billingAccounts(cursor: $0) } }) {
            groups = found
        }
        await read()
    }

    public func read() async {
        let client = context.client
        switch await context.attempt({ try await client.usage() }) {
        case .success(let found): sections = found.sections; phase = .loaded
        case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
        case nil: break
        }
    }

    /// Where a section's link goes: a path is relative to the server.
    public func address(_ link: UsageReport.Link) -> URL? {
        guard let url = URL(string: link.href, relativeTo: context.serverAddress)?.absoluteURL,
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

/// The settings tab Shared Links.
@MainActor
@Observable
public final class SharedLinksPageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var links: [SharedLink] = []
    public private(set) var enabled = true
    public private(set) var problem: LiveProblem?
    public private(set) var revoking: Set<String> = []
    @ObservationIgnored public let context: PageContext

    public init(_ context: PageContext) { self.context = context }

    public func load() async {
        if case .failed = phase { phase = .loading }
        let client = context.client
        switch await context.attempt({ try await client.sharedLinks() }) {
        case .success(let found):
            links = found.items
            enabled = found.enabled ?? true
            phase = .loaded
        case .failure(let refused): if phase != .loaded { phase = .failed(refused) }
        case nil: break
        }
    }

    public func revoke(_ id: String) async {
        guard revoking.insert(id).inserted else { return }
        defer { revoking.remove(id) }
        problem = nil
        let client = context.client
        switch await context.attempt({ try await client.revokeSharedLink(id) }) {
        case .success:
            if let i = links.firstIndex(where: { $0.id == id }) { links[i].status = "revoked" }
        case .failure(let refused):
            problem = refused
            if refused == .gone { await load() }
        case nil: break
        }
    }
}
#endif
