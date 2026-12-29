import CereaCore
import SwiftUI

/// Documents the assistant can search: the knowledge bases, one of them, or a new one.
struct KnowledgePageView: View {
    let store: MacStore
    let context: PageContext

    private var page: KnowledgePageModel {
        store.resourceView.model(context, "knowledge") { KnowledgePageModel($0) }
    }

    var body: some View {
        let page = page
        Group {
            if store.resourceView.knowledgeForm != nil {
                KnowledgeCreateView(store: store, page: page)
            } else if page.open != nil {
                KnowledgeDetailView(store: store, page: page)
            } else {
                KnowledgeListView(store: store, page: page)
            }
        }
        .task(id: ObjectIdentifier(page)) { await page.load() }
    }
}

private struct KnowledgeListView: View {
    let store: MacStore
    let page: KnowledgePageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Documents the assistant can search. They are yours, and you can share them."))
                    .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("New Knowledge Base")) {
                    store.resourceView.knowledgeForm = KnowledgeForm(form: ResourceForm(page.context, KnowledgeBaseDraft()))
                }
                .disabled(page.phase != .loaded)
            }
            KnowledgeNotice(status: page.status)
            ListStates(phase: page.phase, empty: page.bases.isEmpty,
                       nothing: L("No knowledge bases yet. Add some documents and the assistant can search them."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(page.own) { row($0) }
                        if !page.ofProjects.isEmpty {
                            Text(L("Project search indexes")).textFont(12, .semibold).foregroundStyle(Color.inkMuted)
                                .padding(.top, 12).padding(.leading, 10)
                            Text(L("Each project keeps its own search index of its files and, when on, its past chats. It goes with the project."))
                                .textFont(11).foregroundStyle(Color.inkFaint).padding(.leading, 10)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(page.ofProjects) { row($0) }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func row(_ base: KnowledgeBase) -> some View {
        let counts = base.documentCounts
        var tags: [ResourceTag] = []
        if let failed = counts?.failed, failed > 0 { tags.append(ResourceTag(text: L("\(failed) failed"), color: .danger)) }
        if let working = counts?.inProgress, working > 0 { tags.append(ResourceTag(text: L("\(working) preparing"), color: .warn)) }
        if (counts?.total ?? 0) == 0 { tags.append(ResourceTag(text: L("empty"))) }
        else if let ready = counts?.completed, ready > 0 { tags.append(ResourceTag(text: L("\(ready) ready"))) }
        if base.owned != true, base.project == nil { tags.append(ResourceTag(text: L("shared with you"))) }
        return ResourceRow(title: base.project?.name ?? base.name, detail: base.description ?? "", tags: tags) {
            page.show(base.id)
        }
    }
}

/// Said while the server cannot make documents searchable.
private struct KnowledgeNotice: View {
    let status: KnowledgeStatus?

    var body: some View {
        if let status, !status.ready {
            Label((status.detail.map { $0 + " " } ?? "")
                    + L("You can still create a knowledge base and add files. They become searchable once an administrator sets this up."),
                  systemImage: "info.circle")
                .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct KnowledgeCreateView: View {
    let store: MacStore
    let page: KnowledgePageModel

    private func binding<T>(_ path: WritableKeyPath<KnowledgeForm, T>, _ none: T) -> Binding<T> {
        Binding(get: { store.resourceView.knowledgeForm?[keyPath: path] ?? none },
                set: { store.resourceView.knowledgeForm?[keyPath: path] = $0 })
    }

    var body: some View {
        if let open = store.resourceView.knowledgeForm {
            fields(open, open.form)
        }
    }

    private func fields(_ open: KnowledgeForm, _ form: ResourceForm<KnowledgeBaseDraft>) -> some View {
        @Bindable var form = form
        let needsModel = page.status?.ready == true && page.status?.embeddingModelId == nil
        let named = !form.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Knowledge Bases"),
                                   asks: form.dirty || !open.files.isEmpty || !open.note.isEmpty) {
                    store.resourceView.knowledgeForm = nil
                }
                Text(L("New Knowledge Base")).textFont(17, .semibold)
                KnowledgeNotice(status: page.status)
                ResourceFormField(title: L("Name"), problem: form.refused("name") ? L("Give it another name.") : nil) {
                    TextField(L("Team handbook"), text: $form.value.name).textFieldStyle(.roundedBorder).labelsHidden()
                }
                ResourceFormField(title: L("What is in it (optional)")) {
                    TextField(L("What is in it"), text: $form.value.description).textFieldStyle(.roundedBorder).labelsHidden()
                }
                if let models = page.status?.embeddingModelIds, !models.isEmpty {
                    ResourceFormField(title: L("Search model"),
                                      problem: form.refused("embeddingModelId") ? L("Pick a model.") : nil) {
                        Picker(L("Search model"), selection: $form.value.embeddingModelID) {
                            Text(page.status?.embeddingModelId.map { L("Default (\($0))") } ?? L("Choose…")).tag("")
                            ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                if !page.readers.isEmpty {
                    ResourceFormField(title: L("Read documents with")) {
                        KnowledgeReaderPicker(readers: page.readers, selection: $form.value.documentReaderID)
                    }
                }
                ResourceFormField(title: L("Documents (optional)"),
                                  help: L("Each one is named after its file. Word, Excel, PowerPoint, or a PDF with real text in it.")) {
                    VStack(alignment: .leading, spacing: 6) {
                        ResourceUploadZone(title: L("Drop files here")) { files in
                            store.resourceView.knowledgeForm?.files.append(contentsOf: files)
                        }
                        ForEach(Array(open.files.enumerated()), id: \.offset) { index, file in
                            HStack {
                                Text(verbatim: file.lastPathComponent).textFont(12).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Button { store.resourceView.knowledgeForm?.files.remove(at: index) } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .buttonStyle(.plain).foregroundStyle(Color.inkMuted)
                                .accessibilityLabel(L("Remove \(file.lastPathComponent) from the list"))
                            }
                        }
                    }
                }
                ResourceFormField(title: L("Or paste a note (optional)"), help: L("Its first line becomes the title.")) {
                    ResourceTextArea(label: L("Note"), text: binding(\.note, ""), height: 100)
                }
                ResourceFormBar(save: L("Create"), canSave: named && !(needsModel && form.value.embeddingModelID.isEmpty),
                                canDiscard: true, saving: form.saving, problem: form.failure,
                                onSave: { create() }, discard: L("Cancel"),
                                onDiscard: { store.resourceView.knowledgeForm = nil })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func create() {
        guard let open = store.resourceView.knowledgeForm else { return }
        Task { @MainActor in
            var made: String?
            guard await open.form.save({ draft in
                let kept = try await page.create(draft)
                made = page.openID
                return kept
            }), let made else { return }
            // What was added while it was being made goes with it.
            let now = store.resourceView.knowledgeForm
            store.resourceView.knowledgeForm = nil
            await page.fill(made, files: now?.files ?? [], note: now?.note ?? "")
        }
    }
}

/// How documents are read. The empty choice is the server's own.
struct KnowledgeReaderPicker: View {
    let readers: [DocumentReader]
    @Binding var selection: String

    var body: some View {
        Picker(L("Read documents with"), selection: $selection) {
            Text(readers.first { $0.isDefault == true }.map { L("Default (\($0.id))") } ?? L("Default")).tag("")
            ForEach(readers) { Text(verbatim: $0.id).tag($0.id) }
        }
        .labelsHidden().fixedSize()
    }
}
