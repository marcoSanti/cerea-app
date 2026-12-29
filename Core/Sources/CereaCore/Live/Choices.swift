#if os(macOS) || os(Linux)
import Foundation

/// The message box's choices for a chat: approval, web search, knowledge bases, thinking level and
/// dictation.
extension ChatEngine {
    /// Asks before acting, or goes ahead, in the open chat or the one about to start.
    public func setAsks(_ asks: Bool) { account?.setApproval(asks ? .manual : .alwaysAllow) }
    public func setNewChatsAsk(_ asks: Bool) { account?.setDefaultApproval(asks ? .manual : .alwaysAllow) }
    public func setWebSearch(_ on: Bool) { account?.setWebSearch(on) }
    public func setKnowledge(_ bases: [LiveChoices.Base]) { account?.setKnowledge(bases) }
    /// Back to the user's own setting for the model.
    public func defaultEffort() { account?.defaultEffort() }

    /// The knowledge bases to choose from. Nil when they cannot be read.
    public func knowledgeChoices() async -> [LiveChoices.Base]? {
        guard let account, let found = try? await account.client.knowledgeChoices() else { return nil }
        return found
    }

    /// The words of a recording spoken for `chat` (nil: a new one); its next message is marked as
    /// dictated. Nil when it was given up, and, with a notice, when it cannot be written down.
    public func transcribe(_ file: URL, type: String, chat: String? = nil) async -> String? {
        guard let account else { return nil }
        switch await account.attempt({ try await account.client.transcribe(file: file, type: type) }) {
        case .success(let written):
            let text = written.trimmingCharacters(in: .whitespacesAndNewlines)
            if Task.isCancelled { return nil }
            // A new chat may have got its id while the words were written down.
            // Words for an agent session are no chat's: they leave no mark.
            if !text.isEmpty, chat?.hasPrefix("agent/") != true { account.dictatedIn = chat.map { account.madeAs[$0] ?? $0 } ?? "" }
            return text
        case .failure(let error):
            show(.dictation, problem(error))
            return nil
        case nil: return nil
        }
    }
}

extension Account {
    private var startedChat: Chat? { openChat.flatMap { $0.isNew ? nil : $0 } }

    func choices() -> LiveChoices {
        var out = LiveChoices()
        let conversation = startedChat?.conversation
        let features = me?.features ?? [:]
        out.newChatsAsk = settings?.toolApprovalPolicy?.known != .alwaysAllow
        let chosen = conversation?.toolApproval?.known ?? (startedChat == nil ? draftApproval : nil)
        out.asks = chosen.map { $0 != .alwaysAllow } ?? out.newChatsAsk
        out.reviewer = features["toolApprovalAuto"] == true
        if features["webSearch"] == true {
            out.webSearch = conversation?.webSearch ?? (startedChat == nil ? draftWebSearch : nil) ?? settings?.webSearchEnabled ?? false
        }
        out.knowledgeOffered = features["knowledge"] == true && pages.revision >= 2
        out.knowledge = startedChat == nil ? draftKnowledge
            : (conversation?.knowledgeBases ?? []).map { LiveChoices.Base(id: $0.id, name: $0.name) }
        let effort = startedChat == nil ? draftEffort : conversation?.reasoningEffort
        out.effortChosen = effort != nil
        out.canTranscribe = features["transcription"] == true
        out.canAudio = features["audioAttachments"] == true
        out.canImage = features["imageGeneration"] == true
        return out
    }

    func setApproval(_ policy: ToolApproval) {
        guard let chat = startedChat else { draftApproval = policy; return changed() }
        var patch = ConversationPatch()
        patch.setToolApproval(policy)
        change(chat, patch, what: .setting) { $0.toolApproval = Open(policy) }
    }

    func setDefaultApproval(_ policy: ToolApproval) {
        var patch = SettingsPatch()
        patch.setToolApproval(policy)
        Task { [weak self] in
            guard let self else { return }
            switch await attempt({ try await self.client.changeSettings(patch) }) {
            case .success(let found): (settings, settingsSaves) = (found, settingsSaves + 1)
            case .failure(let error): engine.show(.setting, engine.problem(error))
            case nil: return
            }
            changed()
        }
    }

    func setWebSearch(_ on: Bool) {
        guard let chat = startedChat else { draftWebSearch = on; return changed() }
        var patch = ConversationPatch()
        patch.setWebSearch(on)
        change(chat, patch, what: .setting) { $0.webSearch = on }
    }

    func setKnowledge(_ bases: [LiveChoices.Base]) {
        guard let chat = startedChat else {
            draftKnowledge = bases
            knowledgeChoices += 1
            return changed()
        }
        var patch = ConversationPatch()
        patch.setKnowledgeBases(bases.map(\.id))
        change(chat, patch, what: .setting) { $0.knowledgeBases = bases.map { Conversation.KnowledgeBase(id: $0.id, name: $0.name) } }
    }

    func defaultEffort() {
        guard let chat = startedChat else { draftEffort = nil; return changed() }
        var patch = ConversationPatch()
        patch.setReasoningEffort(nil)
        change(chat, patch, what: .setting) { $0.reasoningEffort = nil }
    }
}
#endif
