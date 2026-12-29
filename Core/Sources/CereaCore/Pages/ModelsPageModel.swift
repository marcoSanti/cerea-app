#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Resources, Models: the models, what each may do, the user's custom assistants and the choice of
/// the default.
@MainActor
@Observable
public final class ModelsPageModel {
    public private(set) var phase = ListPhase.loading
    public private(set) var models: [ChatModel] = []
    public private(set) var assistants: [CustomModel] = []
    public private(set) var assistantsPhase = ListPhase.loading
    /// Of the last delete.
    public private(set) var problem: LiveProblem?
    public var search = ""

    @ObservationIgnored public let context: PageContext
    @ObservationIgnored private var reads = 0

    public init(_ context: PageContext) { self.context = context }

    public var settings: SettingsStore { context.userSettings }

    public func load() async {
        reads += 1
        let read = reads
        if case .failed = phase { phase = .loading }
        if case .failed = assistantsPhase { assistantsPhase = .loading }
        async let chosen: Void = settings.load()
        let client = context.client, context = context
        if let answer = await context.attempt({ try await context.all { try await client.models(cursor: $0, limit: 200) } }),
           read == reads {
            switch answer {
            case .success(let found): models = found; phase = .loaded
            case .failure(let problem): if phase != .loaded { phase = .failed(problem) }
            }
        }
        if let answer = await context.attempt({ try await context.all { try await client.customModels(cursor: $0, limit: 100) } }),
           read == reads {
            switch answer {
            case .success(let found): assistants = found; assistantsPhase = .loaded
            case .failure(let problem): if assistantsPhase != .loaded { assistantsPhase = .failed(problem) }
            }
        }
        await chosen
    }

    /// The models that are offered, narrowed by every word of the search.
    public var shown: [ChatModel] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return models.filter { model in
            model.unlisted != true && words.allSatisfy {
                (model.name + " " + model.id + " " + (model.description ?? "")).localizedCaseInsensitiveContains($0)
            }
        }
    }

    public func model(_ id: String) -> ChatModel? { models.first { $0.id == id } }

    /// Nil when the assistant's base model is gone.
    public func base(of assistant: CustomModel) -> ChatModel? { model(assistant.baseModelId) }

    public var defaultID: String? { settings.settings?.defaultModelId }

    public func makeDefault(_ id: String) { settings.change(.defaultModel(id)) }

    // MARK: What a model may do

    public enum Ability: CaseIterable, Sendable {
        case tools, images, reasoning, artifacts
        public var override: SettingsPatch.ModelOverride {
            switch self {
            case .tools: .tools
            case .images: .images
            case .reasoning: .reasoning
            case .artifacts: .artifacts
            }
        }
    }

    /// The user's own choice for it, or nil when the model's word holds.
    public func override(_ ability: Ability, of model: ChatModel) -> Bool? {
        let record: [String: Bool]? = switch ability {
        case .tools: settings.settings?.toolOverrides
        case .images: settings.settings?.imageOverrides
        case .reasoning: settings.settings?.reasoningOverrides
        case .artifacts: settings.settings?.artifactOverrides
        }
        return record?[model.id]
    }

    /// As a chat gets it. A model that can use tools has files in a side panel unless told otherwise.
    public func may(_ ability: Ability, _ model: ChatModel) -> Bool {
        if let chosen = override(ability, of: model) { return chosen }
        return switch ability {
        case .tools: model.abilities?.tools == true
        case .images: model.abilities?.images == true
        case .reasoning: model.abilities?.reasoning == true
        case .artifacts: model.abilities?.tools == true
        }
    }

    /// Nil goes back to what the model says.
    public func set(_ ability: Ability, of model: ChatModel, _ on: Bool?) {
        settings.change(.override(ability.override, model: model.id, on))
    }

    /// After a change of abilities the list says other things.
    public func abilitiesSaved() async {
        let client = context.client, context = context
        if case .success(let found)? = await context.attempt({ try await context.all { try await client.models(cursor: $0, limit: 200) } }) {
            models = found
            context.choicesChanged()
        }
    }

    // MARK: Assistants

    /// The new or changed assistant, in its place by name.
    private func keep(_ assistant: CustomModel) {
        assistants.removeAll { $0.id == assistant.id }
        assistants.append(assistant)
        assistants.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        assistantsPhase = .loaded
        context.choicesChanged()
    }

    /// Nil id makes a new one. For a `ResourceForm`.
    public func save(_ draft: CustomModelDraft, id: String?) async throws -> CustomModel {
        let saved = if let id { try await context.client.updateCustomModel(id, draft) }
            else { try await context.client.createCustomModel(draft) }
        keep(saved)
        return saved
    }

    public func delete(_ id: String) async {
        problem = nil
        let answer = await context.attempt { try await context.client.deleteCustomModel(id) }
        switch answer {
        case .success, .failure(.gone):
            assistants.removeAll { $0.id == id }
            context.choicesChanged()
            // The default may have been this one.
            await settings.load()
        case .failure(let problem): self.problem = problem
        case nil: break
        }
    }
}
#endif
