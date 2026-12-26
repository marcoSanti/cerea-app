import CereaCore
import SwiftUI

struct NewProjectSheet: View {
    let context: PageContext
    let model: ProjectsModel
    let created: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ProjectDraft()
    @State private var pastModel = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("New Project")).textFont(16, .semibold).accessibilityAddTraits(.isHeader)
                Text(L("Give a group of chats the same instructions, files and knowledge."))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ProjectFields(draft: $draft, knowledge: context.has("knowledge"), webSearch: context.has("webSearch"))
                    if draft.indexPastChats && !model.pastModels.isEmpty {
                        PageSection(title: L("Search model")) {
                            Picker(L("Search model"), selection: $pastModel) {
                                Text(L("Default")).tag("")
                                ForEach(model.pastModels.filter { $0 != model.defaultPastModel }, id: \.self) {
                                    Text(verbatim: $0).tag($0)
                                }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                }
                .padding(16)
            }
            Divider()
            HStack(spacing: 10) {
                ProblemLine(problem: model.problem)
                Spacer(minLength: 8)
                if model.busy { ProgressView().controlSize(.small) }
                Button(L("Cancel")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Create Project"), action: create).buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction).disabled(!draft.valid || model.busy)
            }
            .padding(12)
        }
        .frame(width: 520, height: 560)
        .background(Color.page)
        .onAppear {
            model.problem = nil
            draft.webSearch = context.webSearchDefault
        }
        .task { await model.readPastModels() }
    }

    private func create() {
        Task {
            guard let id = await model.create(draft, pastModel: pastModel) else { return }
            dismiss()
            created(id)
        }
    }
}

/// What deleting a project takes with it, with the chats kept on request.
struct DeleteProjectSheet: View {
    let context: PageContext?
    let ids: [String]
    /// What the question is about.
    let title: String
    let delete: (_ keepChats: Bool, _ sessions: SessionsDecision) -> Void
    @State private var keep = false

    var body: some View {
        DeleteSheet(context: context, scope: .projects(ids), kind: ids.count == 1 ? .project : .projects,
                    title: title, keepsChats: keep, returnDeletes: false) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("This deletes:")).textFont(12, .medium)
                if !keep { line(L("Its chats")) }
                line(L("Its notes"))
                line(L("Its files"))
                line(L("Its search index, with the passages of its files and past chats"))
                Text(L("This keeps:")).textFont(12, .medium).padding(.top, 6)
                line(L("The knowledge bases linked to the project"))
                line(L("Other users' chats in a shared project: they go back to their own lists"))
            }
            Toggle(L("Keep the project's chats as regular chats"), isOn: $keep).textFont(13)
        } delete: { delete(keep, $0) }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: "• " + text).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
