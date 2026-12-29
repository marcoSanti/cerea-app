#if os(macOS) || os(Linux)
import Foundation
import Observation

extension CodeCloudEnvironment {
    /// Nothing can be deleted while it is being made.
    public var canDelete: Bool { creating != true && state != "creating" }
    /// Running, or on the way up and maybe never arriving.
    public var canStop: Bool { canDelete && (state == "ready" || state == "starting") }
    /// Neither being made nor on its way up or down.
    public var settled: Bool { canDelete && state != "starting" && state != "stopping" }
}

/// The way a cloud environment comes up, as the web interface shows it.
public enum CloudStep: Int, CaseIterable, Sendable {
    case creating, starting, pairing, ready
}

extension CodeCloudEnvironment {
    /// Where it is on that way; nil when it is not on it.
    public var step: CloudStep? {
        guard creating == true || state == "creating" || state == "starting" else { return nil }
        if computerId != nil { return .pairing }
        return machine?.state == "running" ? .starting : .creating
    }
}

/// The user's computers in the cloud. The feed says nothing about them, so the model asks again
/// while one is on its way up.
@MainActor
@Observable
public final class CloudModel {
    public enum Action: Equatable, Sendable { case starting, stopping, restarting, renaming, deleting }

    public private(set) var list: CodeCloudList?
    public private(set) var phase = CodePhase.loading
    public private(set) var problem: CodeProblem?
    public private(set) var creating = false
    public private(set) var busy: [String: Action] = [:]

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let pause: @Sendable (Double) async -> Void
    @ObservationIgnored private var asked = 0

    public init(_ context: PageContext, pause: (@Sendable (Double) async -> Void)? = nil) {
        self.context = context
        self.pause = pause ?? { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    }

    public var enabled: Bool { list?.enabled == true }
    public var environments: [CodeCloudEnvironment] { list?.environments ?? [] }
    public var limit: Int { list?.limit ?? 0 }
    public var used: Int { list?.used ?? environments.count }
    public var full: Bool { limit > 0 && used >= limit }
    /// The sign-in a cloud computer reaches the models with has run out.
    public var signInAgain: Bool { list?.gatewayAccess?.reason == "sign_in_again" }
    public var canCreate: Bool { enabled && !creating && !full && !signInAgain && list?.hostAvailable != false }

    private var inMotion: Bool {
        creating || environments.contains { ["creating", "starting", "stopping"].contains($0.state) || $0.creating == true }
    }

    public func load() async {
        asked += 1
        let number = asked, client = context.client
        let result = await context.code { try await client.cloudEnvironments() }
        // An older answer does not overwrite a newer one.
        guard number == asked else { return }
        switch result {
        case .success(let found): list = found; phase = .ready
        case .failure(let failed): if list == nil { phase = .failed(failed) }
        case nil: return
        }
    }

    /// Reads now and then for as long as the screen is shown.
    public func watch() async {
        var ticks = 0
        await load()
        while !Task.isCancelled && !context.closed {
            await pause(2.5)
            ticks += 1
            if Task.isCancelled { return }
            if inMotion || ticks % 6 == 0 { await load() }
        }
    }

    /// Takes minutes. The list is read again however it ends: it may have been made.
    public func create(name: String) async {
        guard canCreate else { return }
        creating = true
        problem = nil
        let client = context.client, name = name.trimmingCharacters(in: .whitespaces)
        let result = await context.code { try await client.createCloudEnvironment(name: name) }
        if case .failure(let failed) = result { problem = failed }
        creating = false
        await load()
    }

    private func run(_ id: String, _ action: Action, _ body: @Sendable () async throws -> Void) async -> Bool {
        guard busy[id] == nil else { return false }
        busy[id] = action
        problem = nil
        let result = await context.code(body)
        await load()
        busy[id] = nil
        switch result {
        case .success: return true
        case .failure(let failed): problem = failed; return false
        case nil: return false
        }
    }

    public func start(_ id: String) async {
        let client = context.client
        _ = await run(id, .starting) { try await client.startCloudEnvironment(id) }
    }

    public func stop(_ id: String) async {
        let client = context.client
        _ = await run(id, .stopping) { try await client.stopCloudEnvironment(id) }
    }

    /// Stop, then start: the files stay, and it runs the image set up now.
    public func restart(_ id: String) async {
        let client = context.client
        _ = await run(id, .restarting) {
            try await client.stopCloudEnvironment(id)
            try await client.startCloudEnvironment(id)
        }
    }

    public func rename(_ id: String, to name: String) async {
        let client = context.client, name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = await run(id, .renaming) { try await client.renameCloudEnvironment(id, to: name) }
    }

    public func delete(_ id: String) async {
        let client = context.client
        _ = await run(id, .deleting) { try await client.deleteCloudEnvironment(id) }
    }
}
#endif
