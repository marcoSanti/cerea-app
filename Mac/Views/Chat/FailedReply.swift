import CereaCore
import SwiftUI

/// A reply that failed: the reason, try again, continue from what is there, and another model or
/// thinking level where asking again cannot help.
struct ReplyFailure: View {
    let failure: FailureState
    let messageID: String
    let blocked: Bool
    let actions: MacActions
    let store: MacStore?
    @Environment(\.agentContext) private var agent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FailureView(failure: failure, blocked: blocked) { actions.retry(messageID) }
            if let store, agent == nil, store.transcript.messages.last?.id == messageID { ways(store) }
        }
    }

    private var hasContent: Bool {
        guard let message = store?.transcript.messages.last else { return false }
        return message.blocks.contains { block in
            if case .failure = block { return false }
            return true
        }
    }

    @ViewBuilder private func ways(_ store: MacStore) -> some View {
        let provider = Refusals.provider(failure.reason)
        let levels = Refusals.effort(failure.reason)
        let model = store.composer.models.first { $0.id == store.composer.modelID }
        if let provider {
            Text(provider == .credit
                 ? L("The provider behind \(model?.name ?? L("this model")) has run out of credit, so it refused the request.")
                 : L("The provider behind \(model?.name ?? L("this model")) refused the key, so it refused the request."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
        Flow(spacing: 8) {
            if hasContent, let go = store.chatActions.continueReply {
                Button(L("Continue")) { go(messageID, L("Continue from where you stopped.")) }
                    .buttonStyle(AppButtonStyle()).disabled(blocked || !store.canRevise)
                    .help(L("Asks the model to go on from what is there"))
            }
            if provider != nil, let other = store.chatActions.retryModel {
                Menu(L("Choose another model")) {
                    ForEach(store.composer.models.filter { $0.id != store.composer.modelID }) { model in
                        Button(model.name) { other(messageID, model.id) }
                    }
                }
                .fixedSize().disabled(!store.canRevise)
            }
            if let levels, let think = store.chatActions.retryEffort {
                let offered = (model?.efforts ?? []).filter { $0 != store.composer.effort && (levels.isEmpty || levels.contains($0)) }
                if !offered.isEmpty {
                    Menu(L("Change thinking level")) {
                        ForEach(offered, id: \.self) { level in
                            Button(effortName(level)) { think(messageID, level) }
                        }
                    }
                    .fixedSize().disabled(!store.canRevise)
                }
            }
        }
    }
}
