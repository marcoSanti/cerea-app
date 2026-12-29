import CereaCore
import SwiftUI

/// ⌘K: type part of a name and jump to a page, a chat, a project or a session, or run a command.
struct CommandPalette: View {
    let store: MacStore
    let openSettings: () -> Void
    /// Chats the server found for the words, beyond those listed here.
    @State private var found: [ChatRowState] = []
    @State private var search: Task<Void, Never>? = nil

    var body: some View {
        SearchChooser(placeholder: L("Search chats, projects, pages and commands…"), nothing: L("Nothing matches."),
                      rows: rows, choose: choose, cancel: { store.paletteShown = false }, typed: ask)
            .onDisappear { search?.cancel() }
            .task { await schedules?.load() }
    }

    private var schedules: SchedulesModel? {
        store.pages.flatMap { ToolPage.schedules.available($0) ? store.schedules($0) : nil }
    }

    private func close() { store.paletteShown = false }

    /// Titles of older chats, which only the server knows.
    private func ask(_ words: String) {
        search?.cancel()
        found = []
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2, let context = store.pages else { return }
        search = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  case .success(let page)? = await context.attempt({ try await context.client.conversations(search: words, content: false) }),
                  !Task.isCancelled else { return }
            found = page.items.filter { $0.archivedAt == nil }.map(ChatRowState.init)
        }
    }

    // MARK: What there is

    private struct Command {
        let id: String, title: String, symbol: String
        let run: () -> Void
    }

    private struct Destination {
        let id: String, title: String, symbol: String
        let page: AppPage
    }

    private var commands: [Command] {
        var out: [Command] = [Command(id: "command:new", title: L("New Chat"), symbol: "square.and.pencil") { store.newChat() }]
        if store.agents.ready {
            out.append(Command(id: "command:session", title: L("New Session…"), symbol: "plus.square.on.square") {
                store.startSession()
            })
        }
        if store.can(.chats) {
            out.append(Command(id: "command:archived", title: L("Archived Chats"), symbol: "archivebox") {
                store.chatsTab = .archived
                store.page = .chats
            })
        }
        out.append(Command(id: "command:settings", title: L("Settings…"), symbol: "gearshape", run: openSettings))
        out.append(Command(id: "command:reload", title: L("Reload"), symbol: "arrow.clockwise") {
            store.actions.reload()
            store.agentsActions?.reload()
        })
        return out
    }

    private var pages: [Destination] {
        var all: [Destination] = [Destination(id: "page:chats", title: L("All Chats"), symbol: "tray.full", page: .chats),
                                  Destination(id: "page:agentsStart", title: L("Computers"),
                                              symbol: "desktopcomputer", page: .agentsStart)]
        for tool in ToolPage.allCases {
            all.append(Destination(id: "page:" + tool.rawValue, title: tool.title,
                                   symbol: "wrench.and.screwdriver", page: .tools(tool)))
        }
        for kind in ResourcePage.allCases {
            all.append(Destination(id: "page:" + kind.rawValue, title: kind.paletteTitle,
                                   symbol: "books.vertical", page: .resources(kind)))
        }
        return all.filter { store.can($0.page) }
    }

    private var chats: [ChatRowState] {
        let listed = Set(store.sidebar.chats.map(\.id))
        return store.sidebar.chats + found.filter { !listed.contains($0.id) }
    }

    private func projectName(_ id: String?) -> String? { store.sidebar.projects.first { $0.id == id }?.name }

    private static func sessionID(_ row: AgentRow) -> String { "session:" + row.id.computer + "/" + row.id.agent }

    private func rows(_ query: String) -> [ChooserRow] {
        var items: [QuickSearch.Item] = []
        var symbols: [String: String] = [:]
        for page in pages {
            items.append(QuickSearch.Item(id: page.id, kind: .page, title: page.title))
            symbols[page.id] = page.symbol
        }
        for command in commands {
            items.append(QuickSearch.Item(id: command.id, kind: .command, title: command.title))
            symbols[command.id] = command.symbol
        }
        for chat in chats {
            items.append(QuickSearch.Item(id: "chat:" + chat.id, kind: .chat, title: chat.title,
                                          detail: projectName(chat.projectID)))
        }
        for project in store.sidebar.projects {
            items.append(QuickSearch.Item(id: "project:" + project.id, kind: .project, title: project.name))
        }
        for session in store.knownSessions {
            items.append(QuickSearch.Item(id: Self.sessionID(session), kind: .session, title: session.title,
                                          detail: session.computer))
        }
        for schedule in schedules?.schedules ?? [] {
            items.append(QuickSearch.Item(id: "schedule:" + schedule.id, kind: .schedule, title: schedule.name,
                                          detail: schedule.targetLabel))
        }
        return QuickSearch.results(items, query).map { item in
            let symbol: String, group: String
            switch item.kind {
            case .page: (symbol, group) = (symbols[item.id] ?? "doc", L("Pages"))
            case .command: (symbol, group) = (symbols[item.id] ?? "command", L("Commands"))
            case .chat: (symbol, group) = ("bubble.left", L("Chats"))
            case .project: (symbol, group) = ("folder", L("Projects"))
            case .session: (symbol, group) = ("desktopcomputer", L("Agent Sessions"))
            case .schedule: (symbol, group) = ("calendar.badge.clock", L("Schedules"))
            }
            return ChooserRow(id: item.id, title: item.title, detail: item.detail, symbol: symbol, group: group)
        }
    }

    private func choose(_ row: ChooserRow) {
        close()
        // After the sheet has gone, so that what is asked for gets the keyboard.
        DispatchQueue.main.async { go(row.id) }
    }

    private func go(_ id: String) {
        if let command = commands.first(where: { $0.id == id }) { command.run() }
        else if let page = pages.first(where: { $0.id == id }) { store.page = page.page }
        else if id.hasPrefix("chat:") { store.select(String(id.dropFirst(5))) }
        else if id.hasPrefix("project:") { store.showProject(String(id.dropFirst(8))) }
        else if id.hasPrefix("schedule:") { store.openSchedules { $0.open(String(id.dropFirst(9))) } }
        else if let session = store.knownSessions.first(where: { Self.sessionID($0) == id }) {
            store.openSession(session.id)
        }
    }
}

/// ⌘K over the window.
struct PaletteSheet: ViewModifier {
    @Bindable var store: MacStore
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.sheet(isPresented: $store.paletteShown) {
            CommandPalette(store: store, openSettings: { openSettings() }).environment(store)
        }
    }
}

private extension ResourcePage {
    var paletteTitle: String {
        switch self {
        case .knowledge: L("Knowledge")
        case .memory: L("Memory")
        case .skills: L("Skills")
        case .models: L("Models")
        case .connectors: L("Connectors")
        case .agents: L("Agents")
        }
    }
}
