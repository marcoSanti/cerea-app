#if os(macOS) || os(Linux)
import Foundation
import Observation

/// The list of projects: opening, creating, deleting several.
@MainActor
@Observable
public final class ProjectsModel {
    public let list: ListModel<Project>
    public var picked = RowSelection()
    /// A create or a delete is on its way.
    public private(set) var busy = false
    public var problem: LiveProblem?
    /// The models a new project's past chats can be searched with; empty until asked.
    public private(set) var pastModels: [String] = []
    public private(set) var defaultPastModel: String?

    @ObservationIgnored private let context: PageContext

    public init(_ context: PageContext) {
        self.context = context
        let client = context.client
        list = ListModel(context) { try await client.projects(cursor: $0) }
    }

    /// Creating and the rest came after 0.97.0; there the list and the chats are all there is.
    public var canManage: Bool { context.revision >= 2 }

    /// Only the owner deletes.
    public func owned(_ project: Project) -> Bool { project.role != "member" }

    /// Those chosen that can be deleted, in the order shown: what the bar counts.
    public var chosen: [Project] { list.items.filter { picked.contains($0.id) && owned($0) } }

    /// ⌘-click or ⇧-click. Only the user's own projects are chosen.
    public func pick(_ project: Project, range: Bool) {
        guard owned(project) else { return }
        if range { picked.extend(to: project.id, in: list.items.filter(owned).map(\.id)) }
        else { picked.toggle(project.id) }
    }

    public func load() async { await list.load() }

    public func readPastModels() async {
        guard canManage, pastModels.isEmpty, context.has("knowledge"),
              case .success(let found)? = await context.attempt({ [client = context.client] in try await client.pastChatsModels() })
        else { return }
        pastModels = found.embeddingModelIds
        defaultPastModel = found.defaultEmbeddingModelId
    }

    /// The new project's id.
    public func create(_ draft: ProjectDraft, pastModel: String? = nil) async -> String? {
        guard draft.valid, !busy else { return nil }
        busy = true
        defer { busy = false }
        problem = nil
        var patch = draft.patch(since: nil)
        if draft.indexPastChats, let pastModel, !pastModel.isEmpty { patch.setPastChatsModel(pastModel) }
        let answer = await context.attempt { [client = context.client, patch] in try await client.createProject(patch) }
        switch answer {
        case .success(let made):
            await context.projectsChanged()
            await list.load()
            return made.id
        case .failure(let error): problem = error
        case nil: break
        }
        return nil
    }

    /// Those of `ids` the user owns, which alone can be deleted.
    public func deletable(_ ids: [String]) -> [String] {
        list.items.filter { ids.contains($0.id) && owned($0) }.map(\.id)
    }

    /// Deletes those of `ids` the user owns. What could not be deleted stays picked.
    public func delete(_ ids: [String], keepChats: Bool, sessions: SessionsDecision = .nothing) async {
        let mine = deletable(ids)
        // Kept chats keep their sessions.
        let sessions = keepChats ? .nothing : sessions
        guard !mine.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        var failed: [String] = []
        each: for (index, id) in mine.enumerated() {
            let outcome = await context.deleting(sessions, going: sessions.going(projects: [id])) { [client = context.client] in
                try await client.delete(project: id, keepConversations: keepChats, agents: sessions.agents)
            }
            switch outcome {
            case .done: list.items.removeAll { $0.id == id }
            case .failed(let error):
                // Already gone is done.
                if error == .gone { list.items.removeAll { $0.id == id } } else { failed.append(id); problem = error }
            // The sign-in was given up, or the account is gone: the rest would only ask again.
            case .cancelled:
                failed += mine[index...]
                break each
            }
        }
        for id in mine where !failed.contains(id) { context.forgetProject(id) }
        picked.finished(mine, failed: failed)
        await context.projectsChanged()
        await list.load()
    }
}
#endif
