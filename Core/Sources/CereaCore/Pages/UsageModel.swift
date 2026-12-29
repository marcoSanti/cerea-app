#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The usage line of the account menu. Read when the menu is about to be used, at most once a
/// minute: it asks the server's billing, so not on every change of the window.
@MainActor
@Observable
public final class UsageModel {
    public private(set) var summary: UsageReport.Entry?

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var readAt: Date?

    public init(_ context: PageContext, now: @escaping @Sendable () -> Date = { Date() }) {
        self.context = context
        self.now = now
    }

    public var offered: Bool { context.revision >= 2 && context.has("usage") }

    public func load() async {
        guard offered, readAt.map({ now().timeIntervalSince($0) >= 60 }) ?? true else { return }
        readAt = now()
        switch await context.attempt({ [client = context.client] in try await client.usage() }) {
        case .success(let report): summary = report.summary
        case .failure:
            summary = nil
            readAt = nil
        case nil: break
        }
    }

    #if DEBUG
    public func fill(_ report: UsageReport) {
        summary = report.summary
        readAt = .distantFuture
    }
    #endif
}
#endif
