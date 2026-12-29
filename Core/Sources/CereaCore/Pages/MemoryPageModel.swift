#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Memory: what the assistant remembers. Whether it is used is in the account's settings.
@MainActor
@Observable
public final class MemoryPageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var memories: [Memory] = []
    public private(set) var problem: LiveProblem?
    public private(set) var busy = false
    /// What is being written: a new memory, or one rewritten.
    public var draft = ""
    public var editing: String?
    public var editDraft = ""

    @ObservationIgnored public let context: PageContext
    public var settings: SettingsStore { context.userSettings }

    public init(_ context: PageContext) { self.context = context }

    public var omitted: Int { memories.filter { $0.inPrompt == false }.count }

    public func load() async {
        if case .failed = phase { phase = .loading }
        if settings.settings == nil { Task { await settings.load() } }
        let client = context.client, context = context
        guard let answer = await context.attempt({ try await context.all { try await client.memories(cursor: $0) } }) else { return }
        switch answer {
        case .success(let found): memories = found; phase = .loaded
        case .failure(let refused): if phase != .loaded { phase = .failed(refused) }
        }
    }

    private func act<T: Sendable>(_ action: @escaping @Sendable (CereaClient) async throws -> T,
                                  then: (T) -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let client = context.client
        switch await context.attempt({ try await action(client) }) {
        case .success(let value): then(value)
        case .failure(let refused): problem = refused
        case nil: break
        }
    }

    public func add() async {
        let typed = draft, text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await act({ try await $0.createMemory(text) }) { made in
            // One already there is answered as it is.
            if let i = memories.firstIndex(where: { $0.id == made.id }) { memories[i] = made }
            else { memories.append(made) }
            if draft == typed { draft = "" }
            phase = .loaded
        }
    }

    public func edit(_ memory: Memory) {
        editing = memory.id
        editDraft = memory.text
        problem = nil
    }

    public func saveEdit() async {
        guard let id = editing else { return }
        let text = editDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await act({ try await $0.updateMemory(id, text: text) }) { now in
            if let i = memories.firstIndex(where: { $0.id == id }) { memories[i] = now }
            if editing == id { editing = nil }
        }
    }

    public func delete(_ id: String) async {
        await act({ client -> Bool in
            do { try await client.deleteMemory(id) }
            catch let error as APIError where error.status == 404 {}
            return true
        }) { _ in
            memories.removeAll { $0.id == id }
            if editing == id { editing = nil }
        }
    }
}
#endif
