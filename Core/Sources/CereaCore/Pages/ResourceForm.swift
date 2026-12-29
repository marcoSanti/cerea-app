#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What a save was refused with: the server's words, and the fields it named.
public struct ResourceFormProblem: Error, Equatable, Sendable {
    public var problem: LiveProblem
    /// Without "body.", as `name`.
    public var fields: Set<String>

    public init(problem: LiveProblem, fields: Set<String> = []) {
        self.problem = problem; self.fields = fields
    }
}

extension PageContext {
    /// As `attempt`, keeping the fields the server names when it refuses the request.
    public func attemptForm<T: Sendable>(_ body: () async throws -> T) async -> Result<T, ResourceFormProblem>? {
        var named: Set<String> = []
        let answer = await attempt {
            do { return try await body() } catch let error as APIError {
                named = Set(error.fields.map { String($0.split(separator: ".").last ?? "") })
                throw error
            }
        }
        switch answer {
        case .success(let value): return .success(value)
        case .failure(let problem): return .failure(ResourceFormProblem(problem: problem, fields: named))
        case nil: return nil
        }
    }
}

/// A form with Save and Discard: what was saved, what is typed, and what the server refused.
@MainActor
@Observable
public final class ResourceForm<Value: Equatable & Sendable> {
    public private(set) var saved: Value
    public var value: Value {
        didSet { if value != oldValue { failure = nil } }
    }
    public private(set) var saving = false
    public private(set) var failure: ResourceFormProblem?
    @ObservationIgnored private let context: PageContext

    public init(_ context: PageContext, _ value: Value) {
        self.context = context; saved = value; self.value = value
    }

    public var dirty: Bool { value != saved }

    public func discard() {
        value = saved
        failure = nil
    }

    /// What was read anew: what the user is typing stays.
    public func reload(_ new: Value) {
        if !dirty { value = new }
        saved = new
    }

    /// As `reload`, keeping only the fields the user changed: `follow` takes the others from `new`.
    public func reload(_ new: Value, follow: (inout Value, _ new: Value, _ old: Value) -> Void) {
        var merged = value
        follow(&merged, new, saved)
        saved = new
        value = merged
    }

    public func refused(_ field: String) -> Bool { failure?.fields.contains(field) == true }

    /// Sends what is typed. `action` answers what the server now holds. False when it was not saved.
    @discardableResult
    public func save(_ action: (Value) async throws -> Value) async -> Bool {
        guard !saving else { return false }
        saving = true
        defer { saving = false }
        failure = nil
        let sent = value
        guard let answer = await context.attemptForm({ try await action(sent) }) else { return false }
        switch answer {
        case .success(let now):
            saved = now
            // What was typed meanwhile is kept.
            if value == sent { value = now }
            return true
        case .failure(let problem):
            failure = problem
            return false
        }
    }
}

extension PageContext {
    /// A short list, whole.
    public func all<Item: Decodable & Sendable>(_ fetch: (String?) async throws -> Page<Item>) async throws -> [Item] {
        var out: [Item] = [], cursor: String?
        for _ in 0..<40 {
            let page = try await fetch(cursor)
            out += page.items
            guard let next = page.nextCursor, next != cursor else { break }
            cursor = next
        }
        return out
    }
}
#endif
