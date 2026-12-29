import CereaCore
import SwiftUI

/// The search index over the project's earlier chats: its state, rebuilding it and its model.
struct PastChatsSection: View {
    let model: PastChatsModel
    /// Past chats are searched: the model shows.
    let enabled: Bool
    let shared: Bool
    @State private var choice: String? = nil

    var body: some View {
        PageSection(title: L("Past chats"), note: L("Searched when relevant. Only the parts that match are used.")) {
            ProblemLine(problem: model.problem)
            if let index = model.index {
                HStack(spacing: 8) {
                    Text(L("Search index")).textFont(13, .medium)
                    Text(verbatim: state(index)).textFont(12)
                        .foregroundStyle(index.state.known == .failed ? Color.danger : .inkMuted)
                    if model.busy || model.indexing { ProgressView().controlSize(.small) }
                    if index.canManage == true {
                        if index.state.known == .failed {
                            Button(L("Retry")) { Task { await model.retry() } }.buttonStyle(AppButtonStyle())
                                .disabled(model.busy)
                        }
                        Button(L("Reindex")) { Task { await model.reindex() } }.buttonStyle(AppButtonStyle())
                            .disabled(model.busy || index.state.known == .some(.none))
                    }
                }
                if index.state.known == .failed, let error = index.error {
                    Text(verbatim: error).textFont(12).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if enabled { picker(index) }
                if shared && index.embeddingModelChosen == true {
                    Text(L("Members who can't use this model won't add their chats to this search or use it."))
                        .textFont(12).foregroundStyle(Color.inkMuted)
                }
            } else if model.problem == nil {
                ProgressView().controlSize(.small)
            }
        }
        .task { await model.load() }
        .task(id: model.indexing) { await model.follow() }
        .confirmationDialog(L("Change the search model?"),
                            isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                            presenting: choice) { chosen in
            Button(L("Change and Reindex")) { Task { await model.reindex(model: chosen) } }
        } message: { _ in
            Text(L("\(String(model.toReindex)) chats are read into the search index again."))
        }
    }

    private func state(_ index: PastChatsIndex) -> String {
        if model.busy { return L("Preparing") }
        switch index.state.known {
        case .indexed: return L("Searchable (\(String(index.indexed ?? 0)))")
        case .indexing: return L("Preparing")
        case .failed: return L("Failed (\(String(index.failed ?? 0)))")
        default: return L("Not searchable yet")
        }
    }

    @ViewBuilder private func picker(_ index: PastChatsIndex) -> some View {
        let chosen = index.embeddingModelChosen == true ? index.embeddingModelId ?? "" : ""
        let others = index.embeddingModelIds.filter { $0 != index.defaultEmbeddingModelId }
        if index.canManage == true && (!others.isEmpty || !chosen.isEmpty) {
            Picker(L("Search model"), selection: Binding(get: { chosen }, set: { pick($0, chosen) })) {
                Text(L("Default")).tag("")
                // One chosen that this user cannot list is shown as itself.
                if !chosen.isEmpty && !others.contains(chosen) { Text(verbatim: chosen).tag(chosen) }
                ForEach(others, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .fixedSize().disabled(model.busy)
        } else if let current = index.embeddingModelId {
            Text(L("Search model: \(current)")).textFont(12).foregroundStyle(Color.inkMuted)
        }
    }

    private func pick(_ new: String, _ old: String) {
        guard new != old else { return }
        if model.toReindex > 0 { choice = new } else { Task { await model.reindex(model: new) } }
    }
}
