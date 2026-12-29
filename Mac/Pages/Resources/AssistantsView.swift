import CereaCore
import SwiftUI

/// The user's own assistants: a model with instructions of its own.
struct AssistantsView: View {
    let store: MacStore
    let page: ModelsPageModel
    @State private var deleting: CustomModel?

    var body: some View {
        if let open = store.resourceView.assistantForm {
            AssistantFormView(store: store, page: page, open: open)
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("A model plus instructions of your own. Only you can use them.")).textFont(12).foregroundStyle(Color.inkMuted)
                Spacer(minLength: 8)
                Button(L("New Assistant")) { begin(nil) }.disabled(page.models.isEmpty)
            }
            ResourceProblemLine(problem: page.problem, what: L("Not deleted."))
            SettingFailure(store: page.settings, field: "defaultModel")
            ListStates(phase: page.assistantsPhase, empty: page.assistants.isEmpty,
                       nothing: L("No assistants yet. Pick a model, write its instructions, and you can choose it like any model."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(page.assistants) { row($0) }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .confirmationDialog(L("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { assistant in
            Button(L("Delete"), role: .destructive) { Task { await page.delete(assistant.id) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("Chats on it move to the original model."))
        }
    }

    private func row(_ assistant: CustomModel) -> some View {
        let base = page.base(of: assistant)
        var tags: [ResourceTag] = []
        if page.defaultID == assistant.id { tags.append(ResourceTag(text: L("Default"), color: .brand)) }
        if let base { tags.append(ResourceTag(text: L("based on \(base.name)"))) }
        else if page.phase == .loaded { tags.append(ResourceTag(text: L("\(assistant.baseModelId) is unavailable"), color: .danger)) }
        return ResourceRow(title: assistant.name, detail: assistant.description ?? assistant.systemPrompt ?? "",
                           tags: tags, open: { begin(assistant) }) {
            Menu {
                Button(L("Edit")) { begin(assistant) }
                Button(L("Set as Default")) { page.makeDefault(assistant.id) }
                    .disabled(base == nil || page.defaultID == assistant.id)
                Button(L("New Chat with This Assistant")) {
                    store.newChat()
                    store.actions.selectModel(assistant.id)
                }
                .disabled(base == nil)
                Divider()
                Button(L("Delete…"), role: .destructive) { deleting = assistant }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("Actions for \(assistant.name)"))
        }
    }

    private func begin(_ assistant: CustomModel?) {
        var draft = assistant.map(CustomModelDraft.init) ?? CustomModelDraft()
        if draft.baseModelID.isEmpty { draft.baseModelID = page.shown.first?.id ?? page.models.first?.id ?? "" }
        store.resourceView.assistantForm = AssistantForm(id: assistant?.id, form: ResourceForm(page.context, draft))
    }
}

private struct AssistantFormView: View {
    let store: MacStore
    let page: ModelsPageModel
    let open: AssistantForm

    var body: some View {
        @Bindable var form = open.form
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Assistants"), asks: form.dirty) { store.resourceView.assistantForm = nil }
                Text(verbatim: open.id == nil ? L("New Assistant") : L("Edit Assistant")).textFont(17, .semibold)
                ResourceFormField(title: L("Name"), help: L("Shown when you choose a model. Each one needs its own name."),
                                  problem: form.refused("name") ? L("Give it a name of its own, at most 60 characters.") : nil) {
                    TextField(L("Name"), text: $form.value.name).textFieldStyle(.roundedBorder).labelsHidden()
                }
                ResourceFormField(title: L("Original model"), help: L("The model that does the work. Its abilities carry over."),
                                  problem: form.refused("baseModelId") ? L("Pick a model.") : nil) {
                    Picker(L("Original model"), selection: $form.value.baseModelID) {
                        ForEach(page.models.filter { $0.unlisted != true }) { Text(verbatim: $0.name).tag($0.id) }
                        if page.model(form.value.baseModelID) == nil {
                            Text(L("\(form.value.baseModelID) (no longer available)")).tag(form.value.baseModelID)
                        }
                    }
                    // A long model name is cut short rather than widening the form past the window.
                    .labelsHidden().frame(maxWidth: 360, alignment: .leading)
                }
                ResourceFormField(title: L("Description (optional)"),
                                  problem: form.refused("description") ? L("The description is too long.") : nil) {
                    TextField(L("Description"), text: $form.value.description).textFieldStyle(.roundedBorder).labelsHidden()
                }
                ResourceFormField(title: L("Instructions"),
                                  help: L("Used in every chat on this assistant, after your instructions for every chat."),
                                  problem: form.refused("systemPrompt") ? L("Write its instructions.") : nil) {
                    ResourceTextArea(label: L("Instructions"), text: $form.value.instructions, height: 200)
                }
                ResourceFormBar(save: open.id == nil ? L("Create") : L("Save"),
                                canSave: form.value.complete && (open.id == nil || form.dirty),
                                canDiscard: true, saving: form.saving, problem: form.failure,
                                onSave: { save() }, discard: form.dirty ? L("Discard") : L("Close"),
                                onDiscard: { store.resourceView.assistantForm = nil })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func save() {
        let id = open.id
        Task { @MainActor in
            let saved = await open.form.save { try await CustomModelDraft(page.save($0, id: id)) }
            if saved, store.resourceView.assistantForm?.form === open.form { store.resourceView.assistantForm = nil }
        }
    }
}
