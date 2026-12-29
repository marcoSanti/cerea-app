import CereaCore
import SwiftUI

/// One knowledge base: its documents, adding to it, who reads it and how it is prepared.
struct KnowledgeDetailView: View {
    let store: MacStore
    let page: KnowledgePageModel
    @State private var noteShown = false
    @State private var removing: KnowledgeDocument?
    @State private var reindexing: Reindexing?
    @State private var confirmingDelete = false
    @State private var shareKind = "user"
    @State private var shareWith = ""

    private struct Reindexing: Identifiable {
        /// Nil: the model it has. Empty: the server's default.
        var model: String?
        var id: String { model ?? "current" }
    }

    private var base: KnowledgeBase? { page.open }
    /// A project's own space is kept by the project.
    private var changes: Bool { base?.owned == true && base?.project == nil }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Knowledge Bases")) { page.show(nil) }
                header
                ResourceProblemLine(problem: page.problem)
                if changes { adding }
                documents
                if changes {
                    sharing
                    settings
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .task(id: "\(page.openID ?? "") \(page.work)") { await page.follow() }
        .task(id: page.openID) { await page.readShares() }
        .sheet(isPresented: Binding(get: { page.text != nil }, set: { if !$0 { page.closeText() } })) {
            KnowledgeTextView(page: page)
        }
        .confirmationDialog(L("Remove “\(removing?.title ?? "")”?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { document in
            Button(L("Remove"), role: .destructive) { Task { await page.remove(document: document.id) } }
            Button(L("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("Prepare all documents for search again? This uses your allowance."), isPresented: Binding(
            get: { reindexing != nil }, set: { if !$0 { reindexing = nil } }), presenting: reindexing) { what in
            Button(L("Reindex")) { Task { await page.reindex(model: what.model) } }
            Button(L("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("Delete “\(base?.name ?? "")” and everything in it?"), isPresented: $confirmingDelete) {
            Button(L("Delete"), role: .destructive) { Task { _ = await page.delete() } }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: base?.project?.name ?? base?.name ?? "").textFont(17, .semibold).textSelection(.enabled)
            if let text = base?.description, !text.isEmpty {
                Text(verbatim: text).textFont(13).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if base?.owned != true {
                Text(L("Shared with you. Only its owner can change it.")).textFont(12).foregroundStyle(Color.inkMuted)
            }
            if base?.project != nil {
                Text(L("The search index of a project. Manage it on the project's page.")).textFont(12)
                    .foregroundStyle(Color.inkMuted)
            }
            if changes, base?.stale == true || (base?.documentCounts?.failed ?? 0) > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if base?.stale == true {
                        Text(L("Prepared with an older search model. Reindex to use the current one."))
                            .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    Button(L("Reindex…")) { reindexing = Reindexing(model: nil) }.disabled(page.busy)
                }
            }
        }
    }

    private var adding: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let queue = page.uploads {
                ResourceUploadZone(title: L("Drop files here"),
                                   hint: L("Word, Excel, PowerPoint, or a PDF with real text in it.")) { queue.add($0) }
                ResourceUploadList(queue: queue)
            }
            @Bindable var bound = page
            DisclosureGroup(L("Add a note"), isExpanded: $noteShown) {
                VStack(alignment: .leading, spacing: 6) {
                    ResourceTextArea(label: L("Note"), text: $bound.noteDraft, height: 100)
                    Text(L("Its first line becomes the title.")).textFont(11).foregroundStyle(Color.inkFaint)
                    Button(L("Add Note")) { Task { await page.addNote() } }
                    .disabled(page.noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || page.busy)
                }
                .padding(.top, 6)
            }
            .textFont(12)
            // A note that is not added yet is shown.
            .onChange(of: page.noteDraft, initial: true) { if !page.noteDraft.isEmpty { noteShown = true } }
        }
    }

    private var documents: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Documents (\(page.documents.count))")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            switch page.documentsPhase {
            case .loading:
                ProgressView().controlSize(.small)
            case .failed(let problem):
                ResourceProblemLine(problem: problem)
                Button(L("Try Again")) { Task { await page.readDocuments() } }
            case .loaded:
                if page.documents.isEmpty {
                    Text(L("Nothing in it yet.")).textFont(12).foregroundStyle(Color.inkMuted)
                }
                ForEach(page.documents) { row($0) }
            }
        }
    }

    private func row(_ document: KnowledgeDocument) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: document.title.isEmpty ? L("untitled") : document.title)
                        .textFont(13).lineLimit(1).truncationMode(.middle)
                    ResourceTag(text: state(document), color: color(document))
                    if document.preparing { ProgressView().controlSize(.mini) }
                }
                if let detail = detail(document) {
                    Text(verbatim: detail).textFont(11)
                        .foregroundStyle(document.status == "failed" ? Color.danger : Color.inkMuted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            menu(document)
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    private func menu(_ document: KnowledgeDocument) -> some View {
        Menu {
            Button(L("Show Text")) { Task { await page.readText(document.id) } }
                .disabled(document.status != "ready")
            if document.hasFile == true {
                Button(L("Open Original")) {
                    Task { @MainActor in if let url = await page.file(of: document) { LiveSystem.openDownloaded(url) } }
                }
            }
            if changes {
                Divider()
                if document.status == "failed" {
                    Button(L("Retry")) { Task { await page.retry(document: document.id) } }
                }
                if document.hasFile == true, !document.preparing, !page.readers.isEmpty {
                    Menu(L("Read Again With")) {
                        Button(L("Default")) { Task { await page.reread(document: document.id, reader: nil) } }
                        ForEach(page.readers) { reader in
                            Button(reader.id) { Task { await page.reread(document: document.id, reader: reader.id) } }
                        }
                    }
                }
                Button(L("Remove…"), role: .destructive) { removing = document }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(L("Actions for \(document.title)"))
    }

    private func state(_ document: KnowledgeDocument) -> String {
        switch document.status {
        case "ready": L("ready")
        case "failed": L("failed")
        case "extracting": L("reading")
        case "embedding": L("preparing")
        default: L("waiting")
        }
    }

    private func color(_ document: KnowledgeDocument) -> Color {
        switch document.status {
        case "ready": .inkMuted
        case "failed": .danger
        default: .warn
        }
    }

    private func detail(_ document: KnowledgeDocument) -> String? {
        if document.status == "failed" { return document.error }
        var parts: [String] = []
        if let count = document.chunkCount, document.status == "ready" { parts.append(count == 1 ? L("1 passage") : L("\(count) passages")) }
        if let reader = document.documentReaderId {
            parts.append(document.readerFallback == true
                         ? L("Read with \(reader): the chosen reader was not available to you.")
                         : L("Read with \(reader)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Share it")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("Sharing lets someone read it. Only you can change it.")).textFont(12).foregroundStyle(Color.inkMuted)
            ForEach(page.shares) { share in
                HStack(spacing: 8) {
                    Image(systemName: share.kind == "group" ? "person.3" : "person").foregroundStyle(Color.inkFaint)
                        .accessibilityLabel(share.kind == "group" ? L("Group") : L("User"))
                    Text(verbatim: share.principal).textFont(12).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(L("Stop Sharing")) { Task { await page.stopSharing(share) } }
                        .controlSize(.small).disabled(page.busy)
                }
            }
            HStack(spacing: 8) {
                Picker(L("Share with"), selection: $shareKind) {
                    Text(L("A user")).tag("user")
                    Text(L("A group")).tag("group")
                }
                .labelsHidden().fixedSize()
                .onChange(of: shareKind) { shareWith = "" }
                if shareKind == "group", !page.groups.isEmpty {
                    Picker(L("Group name"), selection: $shareWith) {
                        Text(L("Choose…")).tag("")
                        ForEach(page.groups) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                } else {
                    TextField(shareKind == "user" ? L("Their email address") : L("Group name"), text: $shareWith)
                        .textFieldStyle(.roundedBorder).onSubmit { share() }
                }
                Button(L("Share")) { share() }
                    .disabled(shareWith.trimmingCharacters(in: .whitespaces).isEmpty || page.busy)
            }
        }
    }

    private func share() {
        let kind = shareKind, who = shareWith
        Task { @MainActor in if await page.share(kind: kind, principal: who), shareWith == who { shareWith = "" } }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Settings")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            if !page.readers.isEmpty {
                ResourceFormField(title: L("Read documents with"),
                                  help: L("Applies to files you add from now on.")) {
                    KnowledgeReaderPicker(readers: page.readers, selection: Binding(
                        get: { base?.documentReaderId ?? "" },
                        set: { id in Task { await page.setReader(id.isEmpty ? nil : id) } }))
                }
            }
            if let models = page.status?.embeddingModelIds, !models.isEmpty {
                ResourceFormField(title: L("Search model"),
                                  help: L("Changing it prepares every document again.")) {
                    Picker(L("Search model"), selection: Binding(
                        get: { base?.embeddingModelChosen == true ? base?.embeddingModelId ?? "" : "" },
                        set: { reindexing = Reindexing(model: $0) })) {
                        Text(page.status?.embeddingModelId.map { L("Default (\($0))") } ?? L("Default")).tag("")
                        ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            Button(L("Delete Knowledge Base…"), role: .destructive) { confirmingDelete = true }
        }
        .disabled(page.busy)
    }
}

/// The text of a document, as the search reads it.
private struct KnowledgeTextView: View {
    let page: KnowledgePageModel
    private let most = 50_000

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let text = page.text {
                Text(verbatim: text.title).textFont(15, .semibold).lineLimit(2)
                ScrollView {
                    Text(verbatim: String(text.text.prefix(most))).textFont(12).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if text.text.count > most {
                    Text(L("Showing the first \(most) of \(text.text.count) characters.")).textFont(11)
                        .foregroundStyle(Color.inkFaint)
                }
                HStack {
                    Spacer()
                    Button(L("Close")) { page.closeText() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 480, idealWidth: 620, minHeight: 360, idealHeight: 520)
    }
}
