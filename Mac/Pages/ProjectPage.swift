import CereaCore
import SwiftUI

/// A project: its chats and what every one of them gets.
struct ProjectPage: View {
    let store: MacStore
    let context: PageContext
    let id: String
    @State private var model: ProjectModel? = nil

    var body: some View {
        Group {
            if let model { ProjectContent(store: store, context: context, model: model) }
            else { Color.clear }
        }
        .task {
            if model == nil {
                model = context.project(id, name: store.sidebar.projects.first { $0.id == id }?.name ?? "")
            }
            #if DEBUG
            if let fill = PageSamples.project, let model { fill(model) }
            #endif
            await model?.load()
        }
    }
}

enum ProjectTab: Hashable { case chats, artifacts, settings }

private struct ProjectContent: View {
    let store: MacStore
    let context: PageContext
    @Bindable var model: ProjectModel
    @State private var tab = ProjectTab.chats
    @State private var files: ProjectFilesModel? = nil
    @State private var notes: ProjectNotesModel? = nil
    @State private var past: PastChatsModel? = nil

    var body: some View {
        PageFrame(title: model.name.isEmpty ? L("Project") : model.name, subtitle: subtitle) {
            Button(L("All Projects")) { store.page = .projects }.buttonStyle(AppButtonStyle())
            Button(L("New Chat"), action: newChat).buttonStyle(AppButtonStyle(kind: .primary))
                .disabled(model.busy || model.deleted)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if model.detail != nil {
                    Picker(L("Show"), selection: $tab) {
                        Text(L("Chats")).tag(ProjectTab.chats)
                        Text(L("Artifacts")).tag(ProjectTab.artifacts)
                        Text(L("Settings")).tag(ProjectTab.settings)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if tab == .chats { ProblemLine(problem: model.problem) }
                switch model.phase {
                case .loading:
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let problem):
                    failed(problem)
                case .loaded:
                    if tab == .settings, let files, let notes, let past {
                        ProjectSettings(store: store, model: model, files: files, notes: notes, past: past)
                    } else if tab == .artifacts {
                        ArtifactsList(store: store, context: context, projectID: model.id)
                    } else {
                        ProjectChats(store: store, model: model, newChat: newChat)
                    }
                }
            }
        }
        .onAppear {
            guard files == nil else { return }
            files = context.projectFiles(model.id)
            notes = context.projectNotes(model.id)
            // Back to what was changed and not saved.
            if model.dirty { tab = .settings }
            past = PastChatsModel(context, project: model.id)
            #if DEBUG
            if let files, let notes, let past { PageSamples.projectParts?(files, notes, past) }
            if let shown = PageSamples.projectTab { tab = shown }
            #endif
        }
        .onChange(of: context.chatsRevision) { _, _ in Task { await model.chats.load() } }
        .onChange(of: model.deleted) { _, gone in if gone {
            store.page = .projects
            store.visits.forget(.page(.project(model.id)))
        } }
    }

    private var subtitle: String? {
        guard let detail = model.detail else { return nil }
        if !model.owner {
            return model.canAddFiles && model.canAddNotes
                ? L("This project is shared with you. Only the owner changes its settings; you can add files and notes.")
                : L("This project is shared with you. Only the owner changes its settings.")
        }
        let text = detail.description ?? ""
        return text.isEmpty ? nil : text
    }

    private func failed(_ problem: LiveProblem) -> some View {
        VStack(spacing: 10) {
            Text(problem == .gone ? L("That project is not available. It may have been deleted, or not shared with you.")
                     : LiveMapping.words(problem))
                .textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            if problem != .gone { Button(L("Try Again")) { Task { await model.load() } } }
        }
        .frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func newChat() {
        Task {
            if let id = await model.newChat() {
                store.select(id)
                store.focusComposer += 1
            }
        }
    }
}

private struct ProjectChats: View {
    let store: MacStore
    let model: ProjectModel
    let newChat: () -> Void
    @State private var renaming: ChatRowState? = nil
    @State private var newTitle = ""
    @State private var deleting: ChatRowState? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let others = model.detail?.othersCount, others > 0 {
                Text(others == 1 ? L("1 more chat by other members") : L("\(String(others)) more chats by other members"))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            }
            ListStates(phase: model.chats.phase, empty: model.chats.items.isEmpty && !model.chats.hasMore,
                       nothing: L("No chats yet. Start one and it will use this project's instructions, files and notes."),
                       retry: { Task { await model.chats.load() } }) {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.chats.items) { row($0) }
                        if model.chats.hasMore {
                            ProgressView().controlSize(.small).padding(.vertical, 8)
                                .id(model.chats.items.count)
                                .onAppear { Task { await model.chats.more() } }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .alert(L("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { chat in
            TextField(L("Title"), text: $newTitle)
            Button(L("Save")) {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, title != chat.title { store.actions.rename(chat.id, title) }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let chat = deleting {
                DeleteChatsSheet(context: store.pages, ids: [chat.id], name: chat.title) {
                    store.perform(.delete, on: [chat.id], sessions: $0)
                }
            }
        }
    }

    private func row(_ summary: ConversationSummary) -> some View {
        let chat = ChatRowState(summary)
        return Button { store.select(chat.id) } label: {
            HStack(spacing: 8) {
                if chat.unread {
                    Circle().fill(Color.brandSolid).frame(width: 6, height: 6).accessibilityLabel(L("Unread"))
                }
                Text(verbatim: chat.title).textFont(14, .medium).foregroundStyle(Color.ink).lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let id = summary.model, let name = store.composer.models.first(where: { $0.id == id })?.name {
                    Text(verbatim: name).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                if let date = summary.lastActivity {
                    Text(date, format: .relative(presentation: .named)).textFont(11).foregroundStyle(Color.inkMuted)
                        .help(date.formatted(date: .complete, time: .shortened))
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: Radius.md)
        .contextMenu {
            ChatMenu(store: store, chat: chat, rename: {
                newTitle = chat.title
                renaming = chat
            }, delete: { deleting = chat })
        }
    }
}
