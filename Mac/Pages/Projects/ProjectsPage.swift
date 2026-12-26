import AppKit
import CereaCore
import SwiftUI

/// The user's own projects and those shared with them.
struct ProjectsPage: View {
    let store: MacStore
    let context: PageContext
    @State private var model: ProjectsModel? = nil

    var body: some View {
        Group {
            if let model { ProjectsList(store: store, context: context, model: model) }
            else { Color.clear }
        }
        .task {
            if model == nil { model = ProjectsModel(context) }
            #if DEBUG
            if let fill = PageSamples.projects, let model { fill(model) }
            #endif
            await model?.load()
        }
    }
}

private struct ProjectsList: View {
    let store: MacStore
    let context: PageContext
    @Bindable var model: ProjectsModel
    @State private var creating = false
    @State private var deleting: [Project]? = nil

    var body: some View {
        PageFrame(title: L("Projects"), subtitle: L("Chats that share the same instructions, files and knowledge.")) {
            if model.canManage {
                Button(L("New Project")) { creating = true }.buttonStyle(AppButtonStyle(kind: .primary))
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if !model.chosen.isEmpty { selectionBar }
                ProblemLine(problem: model.problem)
                ListStates(phase: model.list.phase, empty: model.list.items.isEmpty && !model.list.hasMore,
                           nothing: L("No projects yet. Give a group of chats the same instructions and files."),
                           retry: { Task { await model.load() } }) { list }
            }
        }
        .sheet(isPresented: $creating) {
            NewProjectSheet(context: context, model: model) { store.page = .project($0) }
        }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let deleting {
                DeleteProjectSheet(context: context, ids: model.deletable(deleting.map(\.id)),
                                   title: deleting.count == 1 ? L("Delete the project “\(deleting[0].name)”?")
                                       : L("Delete \(String(deleting.count)) projects?")) { keep, sessions in
                    let ids = deleting.map(\.id)
                    Task { await model.delete(ids, keepChats: keep, sessions: sessions) }
                }
            }
        }
        .onExitCommand { model.picked.clear() }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text(L("\(String(model.chosen.count)) selected")).textFont(12, .medium)
            Spacer(minLength: 4)
            if model.busy { ProgressView().controlSize(.small) }
            Button(L("Delete…"), role: .destructive) { deleting = model.chosen }
                .buttonStyle(AppButtonStyle(kind: .deny)).disabled(model.busy)
            IconButton(symbol: "xmark", label: L("Clear Selection"), size: 11) { model.picked.clear() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .card(radius: Radius.md)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.list.items) { project in
                    ProjectCard(project: project, picked: model.picked.contains(project.id)) { clicked(project) }
                        .contextMenu {
                            Button(L("Open")) { store.page = .project(project.id) }
                            if model.canManage && model.owned(project) {
                                Button(L("Delete…"), role: .destructive) { deleting = [project] }
                            }
                        }
                }
                if model.list.hasMore {
                    ProgressView().controlSize(.small).padding(.vertical, 8)
                        .id(model.list.items.count)
                        .onAppear { Task { await model.list.more() } }
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func clicked(_ project: Project) {
        let keys = NSApp.currentEvent?.modifierFlags ?? []
        let selecting = model.canManage && (keys.contains(.command) || keys.contains(.shift) || !model.picked.isEmpty)
        if !selecting { store.page = .project(project.id) }
        else if model.owned(project) { model.pick(project, range: keys.contains(.shift)) }
        else if model.chosen.isEmpty { store.page = .project(project.id) }
    }
}

private struct ProjectCard: View {
    let project: Project
    let picked: Bool
    let open: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Label(project.name, systemImage: "folder").textFont(14, .medium).foregroundStyle(Color.ink).lineLimit(2)
                if let text = project.description, !text.isEmpty {
                    Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if !facts.isEmpty {
                    Text(verbatim: facts.joined(separator: " · ")).textFont(11).foregroundStyle(Color.inkFaint)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: Radius.md, fill: picked ? .selectedFill : .surface,
              stroke: picked ? .brandSolid : over ? .lineStrong : .line)
        .onHover { over = $0 }
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    private var facts: [String] {
        var out: [String] = []
        if let count = project.conversationCount { out.append(count == 1 ? L("1 chat") : L("\(String(count)) chats")) }
        if let count = project.knowledgeBaseIds?.count, count > 0 {
            out.append(count == 1 ? L("1 knowledge base") : L("\(String(count)) knowledge bases"))
        }
        if project.indexPastChats == true { out.append(L("past chats searchable")) }
        if project.role == "member" { out.append(L("shared with you")) }
        else if project.shared == true { out.append(L("shared")) }
        return out
    }
}
