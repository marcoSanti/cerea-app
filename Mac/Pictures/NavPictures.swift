#if DEBUG
import CereaCore
import SwiftUI

/// Finding things and projects: pictures 140 to 159.
extension PictureRunner {
    private static func chats(_ fill: @escaping (ChatsModel) -> Void) -> (MacStore) -> Void {
        { store in
            PageSamples.chats = fill
            store.pages = PageSamples.context()
            store.page = .chats
        }
    }

    private static func projects(_ fill: @escaping (ProjectsModel) -> Void) -> (MacStore) -> Void {
        { store in
            PageSamples.projects = fill
            store.pages = PageSamples.context()
            store.page = .projects
        }
    }

    private static func project(_ tab: ProjectTab, owner: Bool = true, chats: Bool = true) -> (MacStore) -> Void {
        { store in
            PageSamples.project = { model in
                model.fill(PageSamples.projectDetail(owner: owner), name: "Infrastructure",
                           chats: chats ? PageSamples.chatRows() : [], knowledgeBases: PageSamples.knowledgeBases())
            }
            PageSamples.projectParts = PageSamples.fillParts
            PageSamples.projectTab = tab
            PageSamples.artifacts = { $0.fill(PageSamples.artifactList()) }
            store.pages = PageSamples.context()
            store.page = .project("p-infra")
        }
    }

    static let navShots: [Shot] = [
        Shot(name: "144-projects", prepare: projects { $0.list.fill(PageSamples.projectList()) }),
        Shot(name: "144-projects-selected", both: false, prepare: projects {
            $0.list.fill(PageSamples.projectList())
            $0.picked.select(["p-infra"])
        }),
        Shot(name: "144-projects-none", both: false, prepare: projects { $0.list.fill([]) }),
        Shot(name: "145-project-chats", prepare: project(.chats)),
        Shot(name: "145-project-no-chats", both: false, prepare: project(.chats, chats: false)),
        Shot(name: "146-project-settings", prepare: project(.settings)),
        Shot(name: "147-project-artifacts", prepare: project(.artifacts)),
        Shot(name: "146-project-shared-with-you", both: false, prepare: project(.settings, owner: false)),
        Shot(name: "141-all-chats", prepare: chats { $0.fill(PageSamples.chatRows(), hasMore: true) }),
        Shot(name: "141-all-chats-search", both: false,
             prepare: chats { $0.fill(PageSamples.chatRows(found: true), words: "retry") }),
        Shot(name: "141-all-chats-selected", prepare: chats {
            $0.fill(PageSamples.chatRows())
            $0.picked.select(["c0", "c2"])
        }),
        Shot(name: "142-all-chats-archived", both: false,
             prepare: chats { $0.fill(PageSamples.chatRows(archived: true), tab: .archived) }),
        Shot(name: "142-all-chats-nothing", both: false, prepare: chats { $0.fill([], words: "zzz") }),
        Shot(name: "142-all-chats-loading", both: false, prepare: chats { $0.fill([], phase: .loading) }),
        Shot(name: "142-all-chats-failed", both: false, prepare: chats { $0.fill([], phase: .failed(.offline)) }),
        Shot(name: "140-sidebar-unread-and-projects") { store in
            store.select("launch-1")
            store.sidebar.chats.insert(ChatRowState(id: "new-unread", title: "Nightly report", projectID: "p-infra",
                                                    updated: Date(), unread: true), at: 0)
            store.projectsOpen = true
            if let first = store.sidebar.projects.first { store.openProjects = [first.id] }
        },
        Shot(name: "140-sidebar-several", both: false) { store in
            store.select("markdown")
            store.picked.select(["code", "table", "rtl"])
        },
        Shot(name: "140-sidebar-more-failed", both: false) { store in
            store.select("markdown")
            store.sidebar.chats = Array(store.sidebar.chats.prefix(4))
            store.sidebar.hasMore = true
            store.sidebar.moreFailed = true
        },
        Shot(name: "143-jump-to", settle: 1.4, sheet: true) { store in
            store.select("markdown")
            store.paletteShown = true
        },
    ]
}
#endif
