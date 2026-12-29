import CereaCore
import Foundation

/// What the lists of chats do, in the sidebar and on the "All Chats" page.
extension MacStore {
    /// The ids of the sidebar's chat rows, top to bottom: what a ⇧-click runs through.
    var shownChats: [String] {
        sidebarOrder.compactMap { key in
            if case .chat(let id) = key { return id }
            return nil
        }
    }

    /// The chosen chats that are listed, in the order shown.
    var pickedChats: [ChatRowState] {
        let listed = search.isEmpty ? sidebar.chats : found
        return listed.filter { picked.contains($0.id) }
    }

    /// A new chat made in the project and opened.
    @MainActor func newChat(inProject id: String) {
        guard let pages else { return }
        Task {
            switch await pages.newChat(in: id, key: UUID().uuidString) {
            case .success(let chat):
                select(chat)
                projectsOpen = true
                openProjects.insert(id)
                focusComposer += 1
            case .failure(let problem): hint = LiveMapping.words(problem)
            }
        }
    }

    /// The project's page, or its folder in the sidebar where there is no page.
    @MainActor func showProject(_ id: String) {
        if can(.project(id)) {
            page = .project(id)
        } else {
            columns = .all
            projectsOpen = true
            openProjects.insert(id)
        }
    }

    /// Asks first where a chat would leave its project.
    func archive(_ chats: [ChatRowState]) {
        if chats.contains(where: { $0.projectID != nil }) { archivingChats = chats }
        else { perform(.archive, on: chats.map(\.id)) }
    }

    func perform(_ action: ChatAction, on ids: [String], sessions: SessionsDecision = .nothing) {
        guard !ids.isEmpty else { return }
        actions.act(action, ids, sessions) { [weak self] failed in
            self?.picked.finished(ids, failed: failed)
        }
    }

    /// Chats dropped on a project, or back on the list.
    func drop(_ ids: [String], on project: String?) {
        perform(.move(project), on: ids.filter { id in
            sidebar.chats.first { $0.id == id }.map { $0.projectID != project } ?? true
        })
    }
}
