import CereaCore
import SwiftUI

/// Resources, Models: the models, the user's assistants, and the instructions for every chat.
struct ModelsPageView: View {
    @Bindable var store: MacStore
    let context: PageContext

    var body: some View {
        let model = store.resourceView.model(context, "models") { ModelsPageModel($0) }
        @Bindable var view = store.resourceView
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("Show"), selection: $view.modelsTab) {
                Text(L("Models")).tag(ModelsTab.models)
                Text(L("Your Assistants")).tag(ModelsTab.assistants)
                Text(L("Instructions")).tag(ModelsTab.instructions)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            switch view.modelsTab {
            case .models:
                if let id = view.openModel, let chosen = model.model(id) {
                    ModelDetailView(store: store, page: model, chosen: chosen)
                } else {
                    ModelListView(store: store, page: model)
                }
            case .assistants: AssistantsView(store: store, page: model)
            case .instructions: InstructionsView(store: store, context: context)
            }
        }
        .task { await model.load() }
    }
}

private struct ModelListView: View {
    let store: MacStore
    @Bindable var page: ModelsPageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchField(text: $page.search, placeholder: L("Search models"), focus: 0).frame(maxWidth: 320)
            SettingFailure(store: page.settings, field: "defaultModel")
            ListStates(phase: page.phase, empty: page.shown.isEmpty,
                       nothing: page.search.isEmpty ? L("No model is available to you.") : L("No model matches your search."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(page.shown) { model in row(model) }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func row(_ model: ChatModel) -> some View {
        var tags: [ResourceTag] = []
        if page.defaultID == model.id { tags.append(ResourceTag(text: L("Default"), color: .brand)) }
        for ability in ModelsPageModel.Ability.allCases where ability != .artifacts && page.may(ability, model) {
            tags.append(ResourceTag(text: ability.word))
        }
        return ResourceRow(title: model.name, detail: model.description ?? model.id, tags: tags,
                           open: { store.resourceView.openModel = model.id })
    }
}

extension ModelsPageModel.Ability {
    var word: String {
        switch self {
        case .tools: L("tools")
        case .images: L("images")
        case .reasoning: L("reasoning")
        case .artifacts: L("side panel")
        }
    }

    var title: String {
        switch self {
        case .tools: L("Use tools")
        case .images: L("Image input")
        case .reasoning: L("Reasoning")
        case .artifacts: L("Files in a side panel")
        }
    }

    var help: String {
        switch self {
        case .tools: L("Let it use tools: your connectors and the built-in ones.")
        case .images: L("Let users attach images for the model to look at.")
        case .reasoning: L("Let it think before answering, and offer the effort choice.")
        case .artifacts: L("Show longer results in a side panel instead of in the chat.")
        }
    }
}

private struct ModelDetailView: View {
    let store: MacStore
    let page: ModelsPageModel
    let chosen: ChatModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Models")) { store.resourceView.openModel = nil }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: chosen.name).textFont(17, .semibold).textSelection(.enabled)
                    Text(verbatim: chosen.id).textFont(11, design: .monospaced).foregroundStyle(Color.inkFaint)
                        .textSelection(.enabled)
                    if let description = chosen.description {
                        Text(verbatim: description).textFont(13).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let length = chosen.contextLength {
                        Text(L("It reads up to \(length.formatted()) tokens at once.")).textFont(12).foregroundStyle(Color.inkMuted)
                    }
                }
                HStack(spacing: 8) {
                    if page.defaultID == chosen.id {
                        Label(L("The default for new chats"), systemImage: "checkmark.circle.fill").textFont(12)
                    } else {
                        Button(L("Set as Default")) { page.makeDefault(chosen.id) }
                    }
                    Button(L("New Chat with This Model")) {
                        store.newChat()
                        store.actions.selectModel(chosen.id)
                    }
                }
                SettingFailure(store: page.settings, field: "defaultModel")
                Text(L("What it may do")).textFont(13, .semibold)
                ForEach(ModelsPageModel.Ability.allCases, id: \.self) { ability in row(ability) }
                Text(L("These follow what the model says it can do. Change them if that is wrong or missing. They are your own settings, for your next message on."))
                    .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func row(_ ability: ModelsPageModel.Ability) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { page.may(ability, chosen) }, set: { on in set(ability, on) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ability.title).textFont(13)
                    Text(verbatim: ability.help).textFont(11).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            if page.override(ability, of: chosen) != nil {
                HStack(spacing: 6) {
                    Text(L("Changed by you.")).textFont(11).foregroundStyle(Color.warn)
                    Button(L("Follow the Model")) { set(ability, nil) }.buttonStyle(.link).textFont(11)
                        .accessibilityLabel(L("Follow the model for \(ability.title)"))
                }
            }
            SettingFailure(store: page.settings, field: ability.override.rawValue + "/" + chosen.id)
        }
    }

    private func set(_ ability: ModelsPageModel.Ability, _ on: Bool?) {
        page.set(ability, of: chosen, on)
        Task { @MainActor in
            while page.settings.saving { try? await Task.sleep(nanoseconds: 50_000_000) }
            await page.abilitiesSaved()
        }
    }
}
