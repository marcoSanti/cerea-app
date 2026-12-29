import CereaCore
import Foundation
import Observation

/// What is open and typed on the Resources pages. It stays while the user is elsewhere in the window,
/// and goes with the account.
@Observable
final class ResourceViewState {
    @ObservationIgnored private var account: ObjectIdentifier?
    @ObservationIgnored private var kept: [String: AnyObject] = [:]

    var modelsTab = ModelsTab.models
    /// A model's id, when its settings are open.
    var openModel: String?
    var assistantForm: AssistantForm?
    var instructionsForm: ResourceForm<String>?
    var openConnector: String?
    var connectorForm: ConnectorForm?
    var knowledgeForm: KnowledgeForm?
    var skillForm: SkillForm?
    var showsReviewLog = false

    /// The page model of the account that is signed in, made once. Another account starts anew.
    @MainActor
    func model<Model: AnyObject>(_ context: PageContext, _ name: String,
                                 _ make: @MainActor (PageContext) -> Model) -> Model {
        // What was typed for another account is gone already: see `MacStore.pages`.
        if account != ObjectIdentifier(context) { kept = [:]; account = ObjectIdentifier(context) }
        if let found = kept[name] as? Model { return found }
        let made = make(context)
        kept[name] = made
        return made
    }

    func forget() {
        account = nil
        kept = [:]
        modelsTab = .models
        openModel = nil
        assistantForm = nil
        instructionsForm = nil
        openConnector = nil
        connectorForm = nil
        knowledgeForm = nil
        skillForm = nil
        showsReviewLog = false
    }
}

enum ModelsTab: Hashable { case models, assistants, instructions }

/// The assistant being made or changed. `id` is nil for a new one.
struct AssistantForm {
    var id: String?
    var form: ResourceForm<CustomModelDraft>
}

/// The connector being added (`id` nil) or changed, and as it was.
struct ConnectorForm {
    var id: String?
    var before: ConnectorDraft
    var form: ResourceForm<ConnectorDraft>
}

/// The knowledge base being made, with what goes into it once it is there.
struct KnowledgeForm {
    var form: ResourceForm<KnowledgeBaseDraft>
    var files: [URL] = []
    var note = ""
}

/// The skill being written (`id` nil) or rewritten.
struct SkillForm {
    var id: String?
    var form: ResourceForm<String>
}
