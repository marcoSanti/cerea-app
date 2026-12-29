import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// The panel beside the chat: an artifact, a file, or the list of everything the chat holds.
struct FilePanel: View {
    @Bindable var store: MacStore
    let content: PanelContent
    @Environment(\.sidePanelAlone) private var alone

    private var items: ChatItems { store.transcript.items }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch content {
            case .artifact(let identifier, let version):
                if let artifact = items.artifact(identifier) {
                    ArtifactPane(store: store, artifact: artifact, chosen: version).id("artifact/" + identifier)
                } else {
                    missing
                }
            case .loose(let card):
                ArtifactPane(store: store, artifact: .loose(kind: card.kind, title: card.title, language: card.language,
                                                            content: card.content, complete: card.complete), chosen: nil)
                    .id("loose/" + card.id)
            case .file(let name, let version):
                if let made = items.file(name) {
                    FilePane(store: store, made: made, chosen: version).id("file/" + name)
                } else {
                    missing
                }
            case .attached(let file):
                FilePane(store: store, attached: file).id("attached/" + file.id)
            case .shown(let file, let ref, let workspace):
                ShownFilePane(store: store, file: file, ref: ref, workspace: workspace).id("shown/" + file.callID)
            case .list:
                ChatPanelList(store: store)
            case .work(let work, _):
                WorkTranscriptSheet(work: work, context: store.pages, sample: store.sampleWork, inPanel: true)
                    .environment(store).id("work/" + work.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
        // Earlier messages hold earlier versions.
        // One page after the other: one can bring only messages of other branches.
        .task(id: "\(store.transcript.hasEarlier) \(store.transcript.loadingEarlier) \(store.transcript.messages.count)") {
            let transcript = store.transcript
            if transcript.hasEarlier && !transcript.loadingEarlier && !transcript.earlierFailed { store.actions.loadEarlier() }
        }
        // Opening something is asking again for what could not be read before.
        .onChange(of: store.awaitedCard, initial: true) {
            let transcript = store.transcript
            if transcript.hasEarlier && !transcript.loadingEarlier && transcript.earlierFailed { store.actions.loadEarlier() }
        }
        .onChange(of: store.arrivedCard, initial: true) { _, card in if let card { store.showArrived(card) } }
        .onExitCommand {
            guard store.editor == nil, store.fileEdit == nil else { return }
            if store.artifactFills && !alone { store.artifactFills = false } else { store.closePage() }
        }
        .sheet(item: $store.sharing) { request in
            ShareLinkSheet(request: request) { store.sharing = nil }
        }
        .confirmationDialog(L("Discard your edits?"), isPresented: $store.discardAsked) {
            Button(L("Discard"), role: .destructive) { store.discardEdits() }
            if store.editor != nil {
                Button(L("Copy My Text")) {
                    guard let editor = store.editor else { return }
                    Task { @MainActor in
                        await editor.collectPending()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editor.text, forType: .string)
                    }
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("They could not be saved."))
        }
    }

    /// The chat is still being read, as when the panel was opened from a list of artifacts.
    private var reading: Bool {
        let transcript = store.transcript
        return transcript.chat != store.selection || transcript.phase == .loading
            || (transcript.hasEarlier && !transcript.earlierFailed)
    }

    @ViewBuilder private var missing: some View {
        if reading {
            ProgressView(L("Opening…")).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            PanelMessage(text: L("This isn't in the messages shown here."), symbol: "questionmark.folder") {
                if !items.order.isEmpty { Button(L("Show All")) { store.present(.list) } }
            }
        }
    }

    private var isWork: Bool {
        if case .work = content { return true }
        return false
    }

    private var title: String {
        switch content {
        case .artifact(let identifier, let version):
            let artifact = items.artifact(identifier)
            return artifact?.shown(version).title ?? L("Artifact")
        case .loose(let card): return card.title
        case .file(let name, _): return (name as NSString).lastPathComponent
        case .attached(let file): return file.name
        case .shown(let file, _, _): return file.name
        case .list: return L("In This Chat")
        case .work(_, let title): return title
        }
    }

    private var kind: String? {
        func ofFile(_ name: String) -> String? {
            let ending = (name as NSString).pathExtension
            return ending.isEmpty ? nil : UTType(filenameExtension: ending)?.localizedDescription
        }
        switch content {
        case .artifact(let identifier, _): return items.artifact(identifier)?.latest.type.label
        case .loose(let card): return ArtifactKind.normalize(card.kind).label
        case .file(let name, _): return ofFile(name)
        case .attached(let file): return ofFile(file.name)
        case .shown(let file, _, _): return ofFile(file.fileName)
        case .list, .work: return nil
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            if let before = store.panelBack.last {
                IconButton(symbol: "chevron.backward", label: L("Back"), size: 12) { store.present(before) }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title).textFont(13, .semibold).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                if let kind { Text(verbatim: kind).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1) }
            }
            .help(title)
            .onDrag { drag() }
            Spacer(minLength: 4)
            if let item = store.panelItem, items.order.count > 1, let at = items.order.firstIndex(of: item) {
                IconButton(symbol: "chevron.up", label: L("Previous Item"), size: 10) { step(item, -1) }
                    .disabled(at == 0)
                Text(L("\(at + 1) of \(items.order.count)")).textFont(11).foregroundStyle(Color.inkFaint)
                    .monospacedDigit().fixedSize()
                IconButton(symbol: "chevron.down", label: L("Next Item"), size: 10) { step(item, 1) }
                    .disabled(at == items.order.count - 1)
            }
            if content != .list && (!items.order.isEmpty || isWork) {
                IconButton(symbol: "list.bullet", label: L("In This Chat"), size: 12) { store.present(.list) }
            }
            if alone {
                // It has all the room there is.
            } else if store.artifactFills {
                IconButton(symbol: "arrow.down.right.and.arrow.up.left", label: L("Show Beside the Chat"), size: 11) {
                    store.artifactFills = false
                }
            } else {
                IconButton(symbol: "arrow.up.left.and.arrow.down.right", label: L("Enlarge"), size: 11) {
                    store.artifactFills = true
                }
            }
            IconButton(symbol: "xmark", label: L("Close Panel"), size: 11) { store.closePage() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func step(_ item: ChatItem, _ by: Int) {
        guard let next = items.item(item, moved: by) else { return }
        // Stepping through the chat's things is not a way to go back along.
        let before = store.panelBack
        store.open(next)
        store.panelBack = before
    }

    /// An artifact drags out of its title as the file it would be saved as.
    private func drag() -> NSItemProvider {
        guard case .artifact(let identifier, let pick) = content, let artifact = items.artifact(identifier) else {
            return NSItemProvider()
        }
        let version = artifact.shown(pick)
        guard version.complete, !version.deleted, !version.partial else { return NSItemProvider() }
        let name = artifactFileName(identifier: identifier, kind: version.type, language: version.language,
                                    content: version.content)
        return store.actions.copyData(name, Data(version.content.utf8)).flatMap { NSItemProvider(contentsOf: $0) }
            ?? NSItemProvider()
    }
}
