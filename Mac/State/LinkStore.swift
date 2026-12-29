import AppKit
import CereaCore

extension MacStore {
    /// A `cerea://` link: opens or fills in, and does nothing else. One that arrives before the
    /// sign-in waits for it.
    @MainActor func openLink(_ url: URL) {
        guard let pages else {
            pendingLink = url
            return
        }
        pendingLink = nil
        switch AppLink.parse(url, server: pages.serverAddress) {
        case .failure(.otherServer): hint = L("This link is for another server.")
        case .failure(.unknown): hint = L("The app can't open this link.")
        case .success(let link): open(link)
        }
    }

    @MainActor private func open(_ link: AppLink) {
        switch link {
        case .chat(let id, let artifact, let leaf):
            // The question about a changed file comes before anything acts: another branch of the chat
            // shown leaves it too.
            if id != selection || leaf != nil, !mayLeaveFile({ [weak self] in self?.open(link) }) { return }
            select(id)
            if let leaf { actions.showLinkedBranch(leaf, id) }
            if let artifact { present(.artifact(artifact, version: nil)) }
        case .project(let id): showProject(id)
        case .model(let id, let prompt): startChat(prompt: prompt, model: id, link: link)
        case .resources(let section, let item): openResources(section, item: item, link: link)
        case .assistant(let id): openAssistant(id, link: link)
        case .session(let computer, let agent): openSession(AgentRef(computer: computer, agent: agent))
        case .newChat(let prompt, let model): startChat(prompt: prompt, model: model, link: link)
        }
    }

    /// The chat not yet started, with the link's model and text. Nothing is sent.
    @MainActor private func startChat(prompt: String?, model: String?, link: AppLink) {
        if selection != nil, !mayLeaveFile({ [weak self] in self?.open(link) }) { return }
        newChat()
        if let model, !actions.selectLinkedModel(model) { hint = L("The link's model isn't available to you.") }
        guard let prompt else { return }
        if drafts[nil].isEmpty { drafts[nil] = prompt }
        else { hint = L("The link's text was left out: the message field already has text.") }
    }

    /// The page of the tab; where the user does not have it, the models, as the web does.
    @MainActor private func openResources(_ section: AppLink.Section, item: String?, link: AppLink) {
        let wanted: ResourcePage = switch section {
        case .models: .models
        case .memory: .memory
        case .knowledge: .knowledge
        case .skills: .skills
        case .connectors: .connectors
        case .agents: .agents
        }
        let found = can(.resources(wanted)) ? wanted : .models
        guard let context = pages, can(.resources(found)) else { return }
        if page != .resources(found), !mayLeaveFile({ [weak self] in self?.open(link) }) { return }
        page = .resources(found)
        guard found == wanted else { return }
        switch wanted {
        case .models:
            guard let item else { return }
            resourceView.modelsTab = .models
            resourceView.openModel = item
        case .knowledge:
            // One being made keeps what was typed.
            guard let item, resourceView.knowledgeForm == nil else { return }
            resourceView.model(context, "knowledge") { KnowledgePageModel($0) }.show(item)
        case .skills:
            guard let item, resourceView.skillForm?.form.dirty != true else { return }
            resourceView.skillForm = nil
            let model = resourceView.model(context, "skills") { SkillsPageModel($0) }
            Task { await model.show(item) }
        case .memory, .connectors, .agents: break
        }
    }

    /// One of the user's own models: its form, as "Edit" opens it.
    @MainActor private func openAssistant(_ id: String, link: AppLink) {
        guard let context = pages, can(.resources(.models)) else { return }
        if page != .resources(.models), !mayLeaveFile({ [weak self] in self?.open(link) }) { return }
        page = .resources(.models)
        resourceView.modelsTab = .assistants
        guard resourceView.assistantForm?.form.dirty != true else { return }
        let model = resourceView.model(context, "models") { ModelsPageModel($0) }
        Task {
            await model.load()
            guard pages === context, resourceView.assistantForm?.form.dirty != true,
                  let found = model.assistants.first(where: { $0.id == id }) else { return }
            resourceView.assistantForm = AssistantForm(id: found.id,
                                                       form: ResourceForm(context, CustomModelDraft(found)))
        }
    }

    /// The web address, for someone else or for later.
    @MainActor func copyLink(_ link: AppLink) {
        guard let server = pages?.serverAddress, let url = link.webURL(server: server) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}
