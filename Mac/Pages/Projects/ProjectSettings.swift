import CereaCore
import SwiftUI

struct ProjectSettings: View {
    let store: MacStore
    @Bindable var model: ProjectModel
    let files: ProjectFilesModel
    let notes: ProjectNotesModel
    let past: PastChatsModel
    @State private var deleting = false
    @State private var linking = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if model.owner {
                        ProjectFields(draft: $model.draft, knowledge: model.hasKnowledge, webSearch: model.hasWebSearch)
                    } else if let text = model.detail?.instructions, !text.isEmpty {
                        PageSection(title: L("Instructions")) {
                            Text(verbatim: text).textFont(13).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if model.hasKnowledge { ProjectFilesSection(model: files, canAdd: model.canAddFiles) { store.select($0) } }
                    if model.hasNotes { ProjectNotesSection(model: notes, canAdd: model.canAddNotes) { store.select($0) } }
                    if model.hasKnowledge {
                        if model.owner { knowledge }
                        PastChatsSection(model: past, enabled: model.saved.indexPastChats,
                                         shared: model.detail?.shared == true)
                    }
                    if model.canShare {
                        PageSection(title: L("Sharing"),
                                    note: L("Members share instructions, notes, files and past chats, and can add notes and files. Chats stay private. Addresses are not checked, so look out for typos.")) {
                            ShareWith(members: model.detail?.members ?? [], groups: model.groups, busy: model.busy,
                                      add: { await model.share(kind: $0, $1) },
                                      remove: { member in Task { await model.unshare(member) } })
                        }
                    }
                    if model.canDelete {
                        PageSection(title: L("Delete Project")) {
                            Button(L("Delete This Project…"), role: .destructive) { deleting = true }
                                .buttonStyle(AppButtonStyle(kind: .deny)).disabled(model.busy)
                        }
                    }
                    if !model.dirty { ProblemLine(problem: model.problem) }
                }
                .padding(.bottom, 20).padding(.trailing, 6)
            }
            SaveBar(shown: model.owner && model.dirty, saving: model.busy, canSave: model.draft.valid,
                    problem: model.problem, save: { Task { await model.save() } }, discard: { model.discard() })
        }
        .sheet(isPresented: $deleting) {
            DeleteProjectSheet(context: store.pages, ids: [model.id],
                               title: L("Delete the project “\(model.name)”?")) { keep, sessions in
                Task { await model.delete(keepChats: keep, sessions: sessions) }
            }
        }
    }

    private var knowledge: some View {
        PageSection(title: L("Linked knowledge bases"),
                    note: L("Searched when relevant. Linking shares nothing: each member searches only the knowledge bases they can already read.")) {
            ForEach(model.linkedIDs, id: \.self) { id in
                HStack(spacing: 8) {
                    Image(systemName: "books.vertical").textFont(12).foregroundStyle(Color.inkMuted)
                        .accessibilityHidden(true)
                    Text(verbatim: name(id)).textFont(13).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(L("Unlink")) { Task { await model.unlink(id) } }.buttonStyle(.link).textFont(12)
                        .disabled(model.busy).accessibilityLabel(L("Unlink \(name(id))"))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .card(radius: Radius.md)
            }
            if model.unlinked.isEmpty {
                Text(model.knowledgeBases.isEmpty ? L("You have no knowledge bases yet.")
                         : L("Every knowledge base you can use is linked."))
                    .textFont(12).foregroundStyle(Color.inkFaint)
            } else {
                Button(L("Link Knowledge Base…")) { linking = true }.buttonStyle(AppButtonStyle()).disabled(model.busy)
                    .popover(isPresented: $linking) { chooser }
            }
            if store.can(.resources(.knowledge)) {
                Button(L("Create in Resources")) { store.page = .resources(.knowledge) }.buttonStyle(.link).textFont(12)
            }
        }
    }

    private var chooser: some View {
        SearchChooser(placeholder: L("Search your knowledge bases"), nothing: L("No unlinked knowledge base matches."),
                      rows: { query in
                          QuickSearch.ranked(model.unlinked, query, title: \.name, detail: { _ in nil }).map {
                              ChooserRow(id: $0.id, title: $0.name, symbol: "books.vertical")
                          }
                      },
                      choose: { row in
                          linking = false
                          Task { await model.link(row.id) }
                      },
                      cancel: { linking = false })
    }

    private func name(_ id: String) -> String {
        model.knowledgeBases.first { $0.id == id }?.name ?? L("A knowledge base you can no longer read")
    }
}
