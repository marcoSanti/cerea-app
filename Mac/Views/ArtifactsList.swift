import AppKit
import CereaCore
import SwiftUI

/// What the model made in the chats of a project, or of none.
struct ArtifactsList: View {
    let store: MacStore
    let context: PageContext
    /// Nil: the chats in no project.
    let projectID: String?
    @State private var model: ArtifactsModel? = nil

    var body: some View {
        Group {
            if let model { ArtifactRows(store: store, model: model) }
            else { Color.clear }
        }
        .task {
            if model == nil { model = ArtifactsModel(context, projectID: projectID) }
            #if DEBUG
            if let fill = PageSamples.artifacts, let model { fill(model) }
            #endif
            await model?.load()
        }
        .onChange(of: context.chatsRevision) { _, _ in Task { await model?.load() } }
    }
}

private struct ArtifactRows: View {
    let store: MacStore
    @Bindable var model: ArtifactsModel
    @State private var pruning: ArtifactItem? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.projectID == nil ? L("Made by the model in your chats that are not in a project, newest first.")
                     : L("Made by the model in your own chats in this project, newest first."))
                .textFont(12).foregroundStyle(Color.inkMuted)
            SearchField(text: $model.input, placeholder: L("Search artifacts by name"), focus: 0,
                        submit: { Task { await model.search() } })
                .frame(maxWidth: 360)
            ProblemLine(problem: model.problem)
            ListStates(phase: model.list.phase, empty: model.list.items.isEmpty && !model.list.hasMore, nothing: nothing,
                       retry: { Task { await model.load() } }) {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.list.items) { row($0) }
                        if model.list.hasMore {
                            ProgressView().controlSize(.small).padding(.vertical, 8)
                                .id(model.list.items.count)
                                .onAppear { Task { await model.list.more() } }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        // A pause in the typing searches.
        .task(id: model.input) {
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            await model.search()
        }
        .confirmationDialog(L("Delete older versions?"),
                            isPresented: Binding(get: { pruning != nil }, set: { if !$0 { pruning = nil } }),
                            presenting: pruning) { item in
            Button(L("Delete"), role: .destructive) { Task { await model.prune(item) } }
        } message: { item in
            Text(L("The current version of “\(item.name)” stays. Versions with a share link stay too."))
        }
    }

    private var nothing: String {
        if !model.query.isEmpty { return L("No artifacts match “\(model.query)”") }
        return model.projectID == nil
            ? L("No artifacts yet. Files and documents the model makes in chats outside a project appear here.")
            : L("No artifacts yet. Files and documents the model makes in your chats in this project appear here.")
    }

    private func row(_ item: ArtifactItem) -> some View {
        HStack(spacing: 8) {
            Button { open(item) } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.kind == "artifact" ? "doc.richtext" : "doc")
                        .textFont(14).foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name).textFont(13, .medium).foregroundStyle(Color.ink).lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: facts(item)).textFont(11).foregroundStyle(Color.inkMuted).lineLimit(1)
                        if let pruned = model.pruned, pruned.id == item.id {
                            Text(verbatim: words(pruned)).textFont(11).foregroundStyle(Color.ok)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.agent == nil ? L("Open it beside its chat") : L("Open in its session"))
            if model.working == item.id { ProgressView().controlSize(.small) }
            Menu {
                actions(item)
            } label: {
                Image(systemName: "ellipsis").textFont(12, .medium).frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("Actions for \(item.name)"))
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .card(radius: Radius.md)
        .contextMenu { actions(item) }
    }

    @ViewBuilder private func actions(_ item: ArtifactItem) -> some View {
        Button(item.agent == nil ? L("Open Beside Its Chat") : L("Open Session")) { open(item) }
        if let chat = item.conversationId, item.agent == nil { Button(L("Open Chat")) { store.select(chat) } }
        if item.savable {
            Button(L("Open File")) { openFile(item) }
            Button(L("Save As…")) { save(item) }
        }
        if model.canPrune(item) {
            Button(L("Delete Older Versions…"), role: .destructive) { pruning = item }
        }
    }

    private func open(_ item: ArtifactItem) {
        if let agent = item.agent {
            if !store.agents.hidden { store.openSession(AgentRef(computer: agent.computerId, agent: agent.sessionId)) }
        } else if let chat = item.conversationId {
            // A changed PDF asks first.
            if chat != store.selection, !store.mayLeaveFile({ open(item) }) { return }
            store.select(chat)
            // After the chat: choosing another one empties the panel.
            store.present(item.kind == "file" ? .file(item.name, version: nil) : .artifact(item.identifier, version: nil))
        }
    }

    /// Opened only when its kind runs nothing; anything else is shown in the Finder.
    private func openFile(_ item: ArtifactItem) {
        Task {
            guard let url = await model.fetch(item) else { return }
            if LiveSystem.opens.contains(url.pathExtension.lowercased()) { NSWorkspace.shared.open(url) }
            else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private func save(_ item: ArtifactItem) {
        Task {
            guard let held = await model.fetch(item) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = held.lastPathComponent
            guard await panel.begin() == .OK, let url = panel.url else { return }
            do {
                try? FileManager.default.removeItem(at: url)
                // The copy keeps the mark of a download; the user's own copy can be written.
                try FileManager.default.copyItem(at: held, to: url)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            } catch {
                store.hint = L("The file couldn't be saved.")
            }
        }
    }

    private func facts(_ item: ArtifactItem) -> String {
        var out: [String] = []
        if let size = item.size { out.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let count = item.versionCount, count > 1 { out.append(L("\(String(count)) versions")) }
        if item.withheld != nil { out.append(L("The file is withheld.")) }
        if let agent = item.agent {
            let computer = agent.computerName ?? L("a computer")
            out.append(L("Agent on \(computer)"))
        } else if let title = item.conversationTitle {
            out.append(L("From \(title)"))
        }
        if let date = item.updatedAt.flatMap(Self.date) { out.append(date.formatted(.relative(presentation: .named))) }
        return out.joined(separator: " · ")
    }

    private static func date(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private func words(_ pruned: ArtifactsModel.Pruned) -> String {
        pruned.keptShared > 0
            ? L("Older versions deleted: \(String(pruned.deleted)). Kept for share links: \(String(pruned.keptShared)).")
            : L("Older versions deleted: \(String(pruned.deleted)).")
    }
}
