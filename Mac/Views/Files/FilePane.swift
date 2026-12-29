import AppKit
import CereaCore
import PDFKit
import SwiftUI

/// A file in the panel: one a tool made, with its versions, or one that was attached.
struct FilePane: View {
    let store: MacStore
    /// Set for a file a tool made.
    var made: MadeFile? = nil
    var attached: LiveFile? = nil
    /// Nil follows the latest.
    var chosen: String? = nil

    @State private var listed: ConversationFile? = nil
    /// The list of versions was asked for, so the shown content has its name, where it has one.
    @State private var listTried = false
    /// The server's PDF of an Office file, with what it was asked for.
    @State private var previewed: OfficePreview.Answered? = nil
    @State private var previewTries = 0
    @State private var url: URL? = nil
    /// Counts the fetches: a file fetched again has the same address and is drawn anew.
    @State private var fetches = 0
    @State private var loading = true
    @State private var tries = 0
    @State private var preview = true
    /// Why the file is only read, once "Edit" was pressed.
    @State private var readOnly: String? = nil
    @State private var starting = false

    private var versions: MadeFile? {
        guard let made else { return nil }
        return listed.map { made.listed(by: $0) } ?? made
    }

    private var version: MadeVersion? {
        guard let versions else { return nil }
        return versions.versions.first { $0.id == chosen } ?? versions.latest
    }

    private var file: LiveFile? {
        if let attached { return attached }
        guard let made, let version else { return nil }
        return version.file(named: made.name, conversation: store.transcript.chat ?? "")
    }

    /// Another for each content: a reply that writes a file again keeps the version's id.
    private var contentName: String {
        let listedKey = listed?.versions.first { $0.id == version?.versionID }?.contentKey ?? ""
        return "\(version?.writes ?? 0)/\(listedKey)"
    }

    private var contentKey: String { "\(file?.ref?.versionID ?? "")/\(contentName)/\(tries)" }

    private var office: Bool { OfficePreview.makes(name) }

    /// Nil when no PDF is to be asked for, or not yet.
    private var previewRequest: OfficePreview.Request? {
        guard office, store.offersPreviews, let file, !file.withheld, let ref = file.ref,
              made == nil || listTried else { return nil }
        return OfficePreview.Request(ref: ref, content: contentName, tries: tries + previewTries)
    }

    private var name: String { ((made?.name ?? attached?.name ?? "") as NSString).lastPathComponent }
    private var ending: String { (name as NSString).pathExtension.lowercased() }
    private var markdown: Bool { ["md", "markdown"].contains(ending) }

    /// The file as the chat names it.
    private var fullName: String { made?.name ?? attached?.name ?? "" }

    /// The edit of this file, while one is made. It stays on screen when newer versions arrive.
    @MainActor private var editing: (edit: FileEdit, marks: PDFMarks)? {
        guard let edit = store.fileEdit, edit.target.conversation == store.transcript.chat, edit.target.name == fullName,
              let marks = edit.content as? PDFMarks else { return nil }
        return (edit, marks)
    }

    private var newerArrived: Bool {
        guard let edit = editing?.edit, let versions,
              let at = versions.versions.firstIndex(where: { $0.versionID == edit.target.versionID }) else { return false }
        return at < versions.versions.count - 1
    }

    /// PDFs the chat keeps, at their newest version, on a server that takes new versions.
    private var editable: Bool {
        guard ending == "pdf", store.documentCalls, store.transcript.chat != nil, let file, file.ref != nil,
              !file.withheld else { return false }
        guard let versions else { return true }
        return version?.id == versions.latest.id
    }

    var body: some View {
        if let editing {
            PDFEditPane(store: store, edit: editing.edit, marks: editing.marks, newer: newerArrived)
                .task(id: made.map { "\($0.latest.id)/\($0.latest.writes)" }) { await list() }
                // Also on appearing: a kept edit may be from another branch.
                .onChange(of: store.transcript.messages.last?.id, initial: true) { _, leaf in
                    if let leaf { editing.edit.leaf = leaf }
                }
                // A saved attachment is a file of the chat once the chat lists it.
                .onChange(of: editing.edit.listed(in: store.transcript.items)) { _, name in
                    if let name { store.showSaved(name) }
                }
        } else {
            reading
        }
    }

    private var reading: some View {
        VStack(spacing: 0) {
            controls
            if let readOnly { PanelNote(text: readOnly, symbol: "pencil.slash") }
            if let versions, let version, let at = versions.versions.firstIndex(where: { $0.id == version.id }),
               at < versions.versions.count - 1 {
                PanelNote(text: L("This is an earlier version."), symbol: "clock.arrow.circlepath") {
                    Button(L("Open the Current Version")) { show(versions.versions.count - 1) }.controlSize(.small)
                }
            }
            if listed?.versions.first(where: { $0.id == version?.versionID })?.author == "user" {
                PanelNote(text: L("You changed this version."), symbol: "pencil")
            }
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: made.map { "\($0.latest.id)/\($0.latest.writes)" }) { await list() }
        .task(id: contentKey) { await fetch() }
        .task(id: previewRequest) { await preparePreview() }
        .onChange(of: contentKey) { _, _ in readOnly = nil }
    }

    /// As "Edit" on the web: the newest version is read again, and a signed or encrypted file stays
    /// read-only.
    private func startEditing() {
        guard !starting, let file, let ref = file.ref, let chat = store.transcript.chat,
              let context = store.pages else { return }
        starting = true
        readOnly = nil
        let name = fullName, panel = store.panel, client = context.client
        let leaf = store.transcript.messages.last?.id ?? ref.leaf ?? ""
        // Changes of this file that were kept come back before anything is read again.
        if let kept = store.unsavedEdits.takeFile(conversation: chat, name: name, context: context) {
            kept.leaf = leaf
            store.fileEdit = kept
            starting = false
            return
        }
        Task {
            defer { starting = false }
            let listed = await context.attempt { try await client.file(conversation: chat, file: ref.fileID, leaf: leaf) }
            guard case .success(let listing)? = listed else {
                if case .failure(let problem)? = listed { readOnly = LiveMapping.words(problem) }
                return
            }
            let found: FileVersion
            switch FileEdit.editable(listing, version: ref.versionID) {
            case .success(let version): found = version
            case .failure(.newer): return readOnly = L("This file has a newer version, so this one opens read-only.")
            case .failure(.gone): return readOnly = L("The chat no longer keeps this file.")
            }
            guard let url = await store.actions.fetch(file), let loaded = await PDFSignature.load(url),
                  let document = PDFDocument(data: loaded.data) else { return readOnly = L("The file could not be loaded.") }
            if document.isEncrypted { return readOnly = L("Read only: this PDF is encrypted.") }
            if loaded.signed {
                return readOnly = L("Read only: this PDF is digitally signed, and editing it would break the signature.")
            }
            if PDFMarks.isPureXFA(document) {
                return readOnly = L("Read only: this PDF holds a kind of form that cannot be edited here.")
            }
            // The panel moved on meanwhile.
            guard store.panel == panel, store.transcript.chat == chat else { return }
            // Another file's edit is left as when the panel moves on.
            store.endEditing(saving: true)
            let target = FileEdit.Target(conversation: chat, fileID: ref.fileID, versionID: found.id,
                                         contentKey: found.contentKey, name: name)
            let edit = FileEdit(context, target: target, leaf: leaf, content: PDFMarks(document))
            let actions = store.actions
            edit.changed = { actions.reread() }
            store.fileEdit = edit
        }
    }

    /// Who wrote the shown version, once the server's list says it.
    private var author: String? {
        switch listed?.versions.first(where: { $0.id == version?.versionID })?.author {
        case "user": L("Your edits")
        case "assistant": L("The assistant")
        case "tool": L("A tool")
        default: nil
        }
    }

    private var controls: some View {
        Flow(spacing: 8) {
            Image(systemName: "doc").textFont(14).foregroundStyle(Color.inkMuted).frame(width: 22, height: 24)
                .onDrag { url.flatMap { store.actions.copyFile(name, $0) }.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                .help(L("Drag to the Finder or another app"))
                .accessibilityLabel(L("Drag \(name)"))
            if markdown {
                Picker(L("View"), selection: $preview) {
                    Text(L("Preview")).tag(true)
                    Text(L("Source")).tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let versions, let version, versions.versions.count > 1,
               let at = versions.versions.firstIndex(where: { $0.id == version.id }) {
                HStack(spacing: 2) {
                    IconButton(symbol: "chevron.left", label: L("Earlier Version"), size: 10) { show(at - 1) }.disabled(at == 0)
                    Text(L("Version \(at + 1) of \(versions.versions.count)")).textFont(11).foregroundStyle(Color.inkMuted)
                        .monospacedDigit().fixedSize()
                    IconButton(symbol: "chevron.right", label: L("Later Version"), size: 10) { show(at + 1) }
                        .disabled(at == versions.versions.count - 1)
                    if let author {
                        Text(verbatim: author).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                            .fixedSize().padding(.leading, 6)
                    }
                }
            }
            HStack(spacing: 2) {
                OpenInMenu(store: store, name: name, url: url)
                IconButton(symbol: "arrow.down.circle", label: L("Save to This Mac…"), size: 12) {
                    if let file { store.actions.saveLive(file) }
                }
                .disabled(file?.ref == nil)
                ShareButton { url.flatMap { store.actions.copyFile(name, $0) } }
                    .frame(width: 26, height: 24)
                    .disabled(url == nil)
                if let target = linkTarget {
                    IconButton(symbol: "link", label: L("Share Link…"), size: 12) {
                        store.shareLink(target, subtitle: L("File, \(ending.uppercased())"))
                    }
                }
            }
            if editable {
                Button(L("Edit"), action: startEditing).controlSize(.small).padding(.leading, 4).disabled(starting)
                    .accessibilityLabel(L("Edit \(name)"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only a file a run or a tool made can be shared, not an attached one.
    private var linkTarget: ShareTarget? {
        guard store.canShareLinks, let made, let version, version.kept, !version.withheld,
              let fileID = version.fileID, let versionID = version.versionID, let chat = store.transcript.chat else { return nil }
        return ShareTarget(.file(conversation: chat, name: made.name, fileID: fileID, versionID: versionID), title: name)
    }

    @ViewBuilder private var content: some View {
        if file?.withheld == true {
            PanelMessage(text: L("This file was held back and can't be opened."), symbol: "hand.raised")
        } else if file?.ref == nil {
            PanelMessage(text: L("The chat no longer keeps this file."), symbol: "doc.badge.ellipsis")
        } else if office {
            officeContent
        } else {
            original
        }
    }

    /// The file itself, drawn by its kind.
    @ViewBuilder private var original: some View {
        if let url {
            FileView(store: store, url: url, name: name, preview: preview).id(fetches)
        } else if loading {
            opening
        } else {
            PanelMessage(text: L("The file could not be loaded."), symbol: "exclamationmark.triangle") {
                Button(L("Try Again")) { tries += 1 }
            }
        }
    }

    private var opening: some View {
        ProgressView(L("Opening…")).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The server's PDF, only read. Save, Share and the rest stay with the file itself.
    @ViewBuilder private var officeContent: some View {
        switch OfficePreview.shown(offered: store.offersPreviews, wanted: previewRequest, answered: previewed) {
        case .opening:
            opening
        case .pdf(let pdf):
            PDFPane(store: store, url: pdf).id(pdf)
        case .simplified(let again):
            VStack(spacing: 0) {
                if url != nil { SimplifiedPreviewNote(tryAgain: again ? { previewTries += 1 } : nil) }
                original.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .withheld:
            PanelMessage(text: L("This file was held back and can't be opened."), symbol: "hand.raised")
        case .gone:
            PanelMessage(text: L("The chat no longer keeps this file."), symbol: "doc.badge.ellipsis")
        }
    }

    private func preparePreview() async {
        guard let request = previewRequest, previewed?.request != request || previewed?.answer == .failed,
              let answer = await store.actions.officePreview(request), !Task.isCancelled else { return }
        previewed = OfficePreview.Answered(request, answer)
    }

    private func show(_ index: Int) {
        guard let versions, let made, versions.versions.indices.contains(index) else { return }
        store.present(.file(made.name, version: index == versions.versions.count - 1 ? nil : versions.versions[index].id))
    }

    /// All versions the server has, also ones the messages shown do not name.
    private func list() async {
        defer { if !Task.isCancelled { listTried = true } }
        guard let made, store.documentCalls, let context = store.pages, let chat = store.transcript.chat,
              let id = made.latest.fileID else { return }
        let client = context.client
        if case .success(let file)? = await context.attempt({ try await client.file(conversation: chat, file: id) }) {
            listed = file
        }
    }

    private func fetch() async {
        url = nil
        guard let file, file.ref != nil else { return }
        loading = true
        let fetched = await store.actions.fetch(file)
        guard !Task.isCancelled else { return }
        url = fetched
        fetches += 1
        loading = false
    }
}

/// "Open in…": the Mac's apps for this kind of file. A kind that could run something is only shown
/// in the Finder.
private struct OpenInMenu: View {
    let store: MacStore
    let name: String
    let url: URL?

    private var safe: Bool { LiveSystem.opens.contains((name as NSString).pathExtension.lowercased()) }

    var body: some View {
        if let url {
            Menu(L("Open in")) {
                if safe {
                    ForEach(NSWorkspace.shared.urlsForApplications(toOpen: url), id: \.self) { app in
                        Button(FileManager.default.displayName(atPath: app.path)) {
                            guard let copy = store.actions.copyFile(name, url) else { return }
                            NSWorkspace.shared.open([copy], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                    Divider()
                }
                Button(L("Show in Finder")) {
                    guard let copy = store.actions.copyFile(name, url) else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([copy])
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}
