#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Skills: the user's own, and those offered to everybody.
@MainActor
@Observable
public final class SkillsPageModel {
    /// The most a zip to import may be.
    public static let largestZip = 14 << 20
    public static let template = """
    ---
    name: my-skill
    description: What this skill does, in one line the assistant uses to decide when to apply it.
    ---

    # My skill

    When to use it, and the steps to follow.
    """

    public private(set) var phase = ListPhase.loading
    public private(set) var skills: [Skill] = []
    public private(set) var problem: LiveProblem?
    public private(set) var busy = false

    public private(set) var openID: String?
    /// The open skill with its instructions.
    public private(set) var detail: Skill?
    /// One of its files, when shown.
    public private(set) var file: SkillFile?

    @ObservationIgnored public let context: PageContext

    public init(_ context: PageContext) { self.context = context }

    public var own: [Skill] { skills.filter(\.own) }
    public var provided: [Skill] { skills.filter { !$0.own } }
    public var open: Skill? { skills.first { $0.id == openID } }

    public func load() async {
        if case .failed = phase { phase = .loading }
        let client = context.client, context = context
        guard let answer = await context.attempt({ try await context.all { try await client.skills(cursor: $0) } }) else { return }
        switch answer {
        case .success(let found): skills = found; phase = .loaded
        case .failure(let refused): if phase != .loaded { phase = .failed(refused) }
        }
    }

    public func show(_ id: String?) async {
        openID = id
        detail = nil
        file = nil
        problem = nil
        guard let id else { return }
        let client = context.client
        let answer = await context.attempt { try await client.skill(id) }
        guard openID == id else { return }
        switch answer {
        case .success(let found): detail = found
        case .failure(let refused): problem = refused
        case nil: break
        }
    }

    public func showFile(_ path: String?) async {
        file = nil
        problem = nil
        guard let path, let id = openID else { return }
        let client = context.client
        let answer = await context.attempt { try await client.skillFile(id, path: path) }
        guard openID == id else { return }
        switch answer {
        case .success(let found): file = found
        case .failure(let refused): problem = refused
        case nil: break
        }
    }

    private func put(_ skill: Skill) {
        if let i = skills.firstIndex(where: { $0.id == skill.id }) { skills[i] = skill }
        else {
            // The user's own come first, by name.
            let i = skills.firstIndex { !$0.own || $0.name.localizedCaseInsensitiveCompare(skill.name) == .orderedDescending }
            skills.insert(skill, at: i ?? skills.endIndex)
        }
    }

    /// Changes at once, and goes back when the server refuses.
    public func setEnabled(_ id: String, _ on: Bool) async {
        guard let i = skills.firstIndex(where: { $0.id == id }), skills[i].enabled != on, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        skills[i].enabled = on
        let client = context.client
        let answer = await context.attempt { try await client.updateSkill(id, enabled: on) }
        switch answer {
        case .success(let now): put(now)
        case .failure(let refused):
            problem = refused
            if let i = skills.firstIndex(where: { $0.id == id }) { skills[i].enabled = !on }
        case nil: break
        }
    }

    /// For a `ResourceForm` holding a SKILL.md: makes the skill, or rewrites the one with `id`.
    public func save(_ content: String, id: String?) async throws -> String {
        let client = context.client
        let now = try await id == nil ? client.createSkill(content: content) : client.updateSkill(id!, content: content)
        put(now)
        phase = .loaded
        if openID == now.id { detail?.content = content }
        return content
    }

    private func act(_ action: @escaping @Sendable (CereaClient) async throws -> Skill?, then: (Skill?) -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        problem = nil
        let client = context.client
        switch await context.attempt({ try await action(client) }) {
        case .success(let value): then(value); return true
        case .failure(let refused): problem = refused
        case nil: break
        }
        return false
    }

    public func importZip(_ url: URL) async {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        guard let size, size <= Self.largestZip, let data = try? Data(contentsOf: url) else {
            problem = size == nil ? .unsupportedFile : .tooLarge
            return
        }
        let name = url.lastPathComponent
        _ = await act({ try await $0.importSkill(zip: data, fileName: name) }) { if let made = $0 { put(made) } }
    }

    public func delete(_ id: String) async {
        _ = await act({ try await $0.deleteSkill(id); return nil }) { _ in
            skills.removeAll { $0.id == id }
            if openID == id { openID = nil; detail = nil; file = nil }
        }
    }

    public func removeFile(_ path: String) async {
        guard let id = openID else { return }
        _ = await act({ try await $0.deleteSkillFile(id, path: path) }) { now in
            guard let now else { return }
            put(now)
            if openID == id { detail?.files = now.files }
            if file?.path == path { file = nil }
        }
    }
}
#endif
