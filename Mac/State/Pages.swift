import CereaCore
import Foundation

/// The pages of the window besides a chat and a session, as the web interface has them.
enum AppPage: Hashable {
    case chats
    case projects
    case project(String)
    /// The start page of coding agents.
    case agentsStart
    /// A folder of a computer.
    case folder(computer: String, folder: String)
    case tools(ToolPage)
    case resources(ResourcePage)
}

/// The web's Tools.
enum ToolPage: String, CaseIterable, Hashable { case schedules, extraction, transcription, speech }

/// The web's Resources.
enum ResourcePage: String, CaseIterable, Hashable { case knowledge, memory, skills, models, connectors, agents }

extension AppPage {
    /// Whether the app has the page and the server what it needs. A page that is not there has no row.
    /// Each page adds itself here once it works.
    @MainActor func available(_ context: PageContext) -> Bool {
        switch self {
        case .chats, .projects, .project: true
        case .folder: context.revision >= 2
        case .agentsStart: context.has("agents") && context.revision >= 2
        case .resources(let kind): kind.available(context)
        case .tools(let tool): tool.available(context)
        }
    }
}

extension MacStore {
    func pageOpened() {
        editing = nil
        hint = nil
        panel = nil
        // Also one asked for that is not on screen yet.
        leaveSession()
        keyboard.wentElsewhere()
    }

    @MainActor func can(_ page: AppPage) -> Bool { pages.map { page.available($0) } ?? false }
}

extension ResourcePage {
    /// Each kind adds itself once it works.
    @MainActor func available(_ context: PageContext) -> Bool {
        switch self {
        case .models, .connectors: true
        case .knowledge: context.has("knowledge") && context.revision >= 2
        case .memory: context.has("memory") && context.revision >= 2
        case .skills: context.revision >= 2
        case .agents: context.has("agents") && context.revision >= 2
        }
    }
}
