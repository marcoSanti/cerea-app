#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A computer's profiles for delegated work, as it answers.
struct DelegateProfileSet: Decodable {
    struct Profile: Decodable { var name: String; var modelId: String }
    var defaultProfile: String?
    @Lossy var profiles: [Profile]
}

extension CereaClient {
    func delegateProfiles(computer: String) async throws -> DelegateProfileSet {
        try await decode(Call(path: ["agents", "profiles"], query: [("computerId", computer)], timeout: Self.computerWait))
    }

    /// Replaces the whole set; answers what the computer kept.
    func setDelegateProfiles(computer: String, default chosen: String?,
                             profiles: [(name: String, model: String)]) async throws -> DelegateProfileSet {
        let list = profiles.map { JSONValue.object(["name": .string($0.name), "modelId": .string($0.model)]) }
        return try await decode(Call(method: "PUT", path: ["agents", "profiles"],
                                     body: try Self.json(["computerId": .string(computer),
                                                          "defaultProfile": chosen.map(JSONValue.string) ?? .null,
                                                          "profiles": .array(list)]),
                                     timeout: Self.computerWait))
    }
}

/// Why a computer's profiles can't be edited now.
public enum DelegateProfilesUnavailable: Equatable, Sendable {
    case offline
    /// Its galopin is from before profiles.
    case tooOld
    /// Enrolled without agent tools: there is nothing to delegate with.
    case toolsOff

    public static func of(_ computer: AgentComputer) -> DelegateProfilesUnavailable? {
        if computer.status != .online { return .offline }
        if computer.abilities.delegateProfiles { return nil }
        return computer.abilities.agentTools ? .tooOld : .toolsOff
    }
}

/// What keeps a set from being saved.
public enum DelegateProfileFault: Equatable, Sendable {
    case noName
    case invalidName(String)
    case twice(String)
    case noModel(String)
}

/// The profiles of one computer while they are edited: a local copy, saved as a whole.
@MainActor
@Observable
public final class DelegateProfilesModel {
    public struct Row: Identifiable, Equatable, Sendable {
        /// The name changes as it is typed.
        public let id: Int
        public var name: String
        public var model: String
    }

    public static let most = 32

    public private(set) var phase = CodePhase.loading
    public private(set) var rows: [Row] = []
    public private(set) var defaultRow: Int?
    public private(set) var models: [AgentEngineModel] = []
    public private(set) var saving = false
    /// Why the last save was not taken.
    public private(set) var problem: CodeProblem?
    public private(set) var saved = false
    /// The computer's set was no longer the one loaded here, so nothing was sent. Saving again replaces it.
    public private(set) var changedThere = false

    /// The computer's set as last read or written.
    private struct Held: Equatable {
        var models: [String: String]
        var chosen: String?

        init(_ profiles: [(name: String, model: String)], chosen: String?) {
            models = Dictionary(profiles.map { ($0.name, $0.model) }, uniquingKeysWith: { a, _ in a })
            self.chosen = chosen.flatMap { models[$0] == nil ? nil : $0 }
        }
        init(_ set: DelegateProfileSet) {
            self.init(set.profiles.map { (name: $0.name, model: $0.modelId) }, chosen: set.defaultProfile)
        }
    }

    @ObservationIgnored private var held: Held?
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String

    public init(_ context: PageContext, computer: String) { self.context = context; self.computer = computer }

    public func load() async {
        phase = .loading
        problem = nil
        saved = false
        changedThere = false
        let client = context.client, id = computer
        let found = await context.code { () async throws -> (DelegateProfileSet, [AgentEngineModel]) in
            let set = try await client.delegateProfiles(computer: id)
            let engine = try await client.agentEngines(computer: id).first?.id ?? "opencode"
            return (set, try await client.agentModels(computer: id, engine: engine, workspace: nil))
        }
        switch found {
        case .success(let (set, offered)):
            models = offered
            take(set)
            phase = .ready
        case .failure(let failed): phase = .failed(failed)
        case nil: break
        }
    }

    private func take(_ set: DelegateProfileSet) {
        rows = set.profiles.map { profile in
            serial += 1
            return Row(id: serial, name: profile.name, model: profile.modelId)
        }
        defaultRow = rows.first { $0.name == set.defaultProfile }?.id
        held = Held(set)
    }

    /// Lower case, spaces as "-", and no leading "-" or "_": what a phone or an autocorrection
    /// typed is folded into the allowed form rather than refused.
    public static func normalised(_ name: String) -> String {
        let joined = name.lowercased().split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace)
            .joined(separator: "-")
        return String(joined.drop { $0 == "-" || $0 == "_" })
    }

    static func valid(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil && !name.contains("\n")
    }

    public var fault: DelegateProfileFault? {
        var seen: Set<String> = []
        for row in rows {
            if !Self.valid(row.name) { return row.name.isEmpty ? .noName : .invalidName(row.name) }
            if !seen.insert(row.name).inserted { return .twice(row.name) }
            if row.model.isEmpty { return .noModel(row.name) }
        }
        return nil
    }

    public var editable: Bool { phase == .ready && !saving }
    public var canAdd: Bool { editable && rows.count < Self.most && !models.isEmpty }
    public var canSave: Bool { editable && fault == nil }

    public func add() {
        guard canAdd else { return }
        serial += 1
        rows.append(Row(id: serial, name: "", model: models.first?.id ?? ""))
        saved = false
    }

    public func remove(_ id: Int) {
        guard editable else { return }
        rows.removeAll { $0.id == id }
        if defaultRow == id { defaultRow = nil }
        saved = false
    }

    public func rename(_ id: Int, to name: String) {
        guard editable, let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let next = Self.normalised(name)
        if rows[i].name != next { rows[i].name = next; saved = false }
    }

    public func setModel(_ id: Int, _ model: String) {
        guard editable, let i = rows.firstIndex(where: { $0.id == id }), rows[i].model != model else { return }
        rows[i].model = model
        saved = false
    }

    public func setDefault(_ id: Int?) {
        guard editable, defaultRow != id else { return }
        defaultRow = id
        saved = false
    }

    public func save() async {
        guard canSave else { return }
        saving = true
        problem = nil
        saved = false
        changedThere = false
        defer { saving = false }
        let client = context.client, id = computer
        let chosen = rows.first { $0.id == defaultRow }?.name
        let list = rows.map { (name: $0.name, model: $0.model) }
        let read = { try await client.delegateProfiles(computer: id) }
        // The whole set is replaced: what someone else changed since it was loaded is said first.
        switch await context.code(read) {
        case .success(let there):
            let now = Held(there)
            if now != held {
                held = now
                changedThere = true
                return
            }
        case .failure(let failed): return problem = failed
        case nil: return
        }
        switch await context.code({ try await client.setDelegateProfiles(computer: id, default: chosen, profiles: list) }) {
        case .success(let kept):
            take(kept)
            saved = true
        case .failure(let failed):
            problem = failed
            // It may have been done: saved when the computer has what was sent. Else what was typed stays.
            if failed == .unsure || failed == .offline, case .success(let now)? = await context.code(read),
               Held(now) == Held(list, chosen: chosen) {
                take(now)
                problem = nil
                saved = true
            }
        case nil: break
        }
    }
}
#endif
