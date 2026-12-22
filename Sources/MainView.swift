import SwiftUI
import WebKit

enum SidebarMode: String, CaseIterable { case chats = "Chats", recent = "Recent", agents = "Agents" }

struct MainView: View {
    @ObservedObject var app: AppModel
    @State private var selection: String?          // a conversation id, or "new"
    @State private var mode: SidebarMode = .chats
    @State private var showSettings = false
    @State private var webPath: WebTarget?
    @StateObject private var agents = AgentsModel()
    @State private var reauth: WebTarget?
    @State private var renaming: ConvSummary?
    @State private var renameText = ""
    @State private var deleting: ConvSummary?

    struct WebTarget: Identifiable { let path: String; var id: String { path } }

    private func enterAgents() {
        agents.api = app.api
        agents.onUnauthorized = { Task { await app.checkSession() } }
        agents.startPolling()
        Task { await agents.load() }
    }

    private func startReauth() {
        Task { reauth = WebTarget(path: await app.api?.codeReauthPath() ?? "/login?reauth=1&next=/code") }
    }

    var body: some View {
        NavigationSplitView {
            Sidebar(app: app, agents: agents, signInAgain: startReauth, selection: $selection, mode: $mode, showSettings: $showSettings,
                    rename: { renaming = $0; renameText = $0.title }, delete: { deleting = $0 },
                    openWeb: { webPath = WebTarget(path: "/conversation/\($0.id)") })
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            if mode == .agents {
                AgentDetailView(agents: agents, openWeb: { webPath = WebTarget(path: $0) })
            } else if let sel = selection, let s = app.session(for: sel) {
                ChatDetailView(app: app, session: s,
                               openWeb: { if let id = s.conversationId { webPath = WebTarget(path: "/conversation/\(id)") } })
                    .id(sel)
            } else {
                Color.pageBg.ignoresSafeArea()
            }
        }
        .tint(Color.brandSolid)
        .onChange(of: mode) { _, m in
            if m == .agents { enterAgents() } else { agents.stopPolling() }
        }
        .sheet(item: $reauth) { t in
            if let server = app.server {
                NavigationStack {
                    CereaWebView(server: server, path: t.path, onFinish: {
                        Task {
                            for c in await WKWebsiteDataStore.default().httpCookieStore.allCookies() { HTTPCookieStorage.shared.setCookie(c) }
                            if await app.api?.codeFresh() == true { reauth = nil; await agents.load() }
                        }
                    })
                    .navigationTitle("Sign in").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { reauth = nil } } }
                }
            }
        }
        .onAppear {
            if selection == nil {
                #if DEBUG
                selection = ProcessInfo.processInfo.environment["CEREA_DEBUG_OPEN"] ?? "new"
                if let a = ProcessInfo.processInfo.environment["CEREA_DEBUG_AGENT"] {
                    mode = .agents; enterAgents()
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); agents.selection = a.isEmpty ? nil : a }
                }
                #else
                selection = "new"
                #endif
            }
        }
        .onChange(of: app.conversations) { _, list in
            // A chat made in the "new" slot appears in the list: the slot moves onto it.
            if selection == "new", let id = app.pendingNewId, list.contains(where: { $0.id == id }),
               let moved = app.adoptNewSession() { selection = moved }
        }
        .sheet(isPresented: $showSettings) { SettingsView(app: app, openWeb: { webPath = WebTarget(path: $0) }) }
        .sheet(item: $webPath) { t in
            if let server = app.server {
                NavigationStack {
                    CereaWebView(server: server, path: t.path)
                        .navigationTitle("Cerea").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { webPath = nil } } }
                }
            }
        }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let c = renaming { Task { await app.rename(c, to: renameText) } } }
        }
        .confirmationDialog("Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { c in
            Button("Delete", role: .destructive) {
                Task { await app.delete(c); if selection == c.id { selection = "new" } }
            }
        } message: { c in Text("\u{201C}\(c.title)\u{201D} will be removed.") }
    }
}


// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var app: AppModel
    @ObservedObject var agents: AgentsModel
    let signInAgain: () -> Void
    @Binding var selection: String?
    @Binding var mode: SidebarMode
    @Binding var showSettings: Bool
    let rename: (ConvSummary) -> Void
    let delete: (ConvSummary) -> Void
    let openWeb: (ConvSummary) -> Void
    @State private var projectsOpen = true
    @State private var openProjects: Set<String> = []

    private var modes: [SidebarMode] { app.agentsEnabled ? SidebarMode.allCases : [.chats, .recent] }

    var body: some View {
        VStack(spacing: 0) {
            header
            SegmentedSwitch(items: modes, selection: $mode).padding(.horizontal, 14).padding(.bottom, 10)
            if mode == .chats { searchField }
            content
            footer
        }
        .background(Color.pageBg)
        .toolbar(.hidden, for: .navigationBar)
    }

    // Header: the mark, the name, and New chat.
    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image("Logo").resizable().renderingMode(.template).scaledToFit().frame(width: 34, height: 26).foregroundStyle(Color.ink)
                Text("Cerea").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.ink)
                Spacer()
            }
            Button { selection = "new"; if mode == .agents { mode = .chats } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil").font(.system(size: 15, weight: .medium))
                    Text("New chat").font(.system(size: 15, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(selection == "new" && mode != .agents ? Color.selectedFill : Color.hoverFill, in: RoundedRectangle(cornerRadius: Radius.lg))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Color.inkFaint)
            TextField("Search chats", text: $app.search)
                .font(.system(size: 15)).submitLabel(.search)
                .onSubmit { Task { await app.reloadList() } }
                .onChange(of: app.search) { _, v in if v.isEmpty { Task { await app.reloadList() } } }
            if !app.search.isEmpty {
                Button { app.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.line, lineWidth: 1))
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .chats: chatsList
        case .recent: recentList
        case .agents: AgentsList(agents: agents, signIn: signInAgain)
        }
    }

    // Chats: Projects branch, then the chats that belong to no project, grouped by day.
    private var chatsList: some View {
        let searching = !app.search.isEmpty
        let loose = app.conversations.filter { $0.projectId == nil || searching }
        return List {
            if let e = app.listError { Text(e).font(.footnote).foregroundStyle(Color.danger).listRowBackground(Color.clear) }
            if !app.projects.isEmpty && !searching {
                Section {
                    if projectsOpen {
                        ForEach(app.projects) { p in
                            projectRow(p)
                            if openProjects.contains(p.id) {
                                ForEach(app.conversations.filter { $0.projectId == p.id }) { c in chatRow(c).padding(.leading, 18) }
                            }
                        }
                    }
                } header: {
                    Button { withAnimation(.easeOut(duration: 0.15)) { projectsOpen.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text("Projects")
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(projectsOpen ? 90 : 0))
                            Spacer()
                        }
                    }.buttonStyle(.plain).sectionHeader()
                }
            }
            ForEach(DayGroup.groups(loose)) { g in
                Section {
                    ForEach(g.items) { chatRow($0) }
                } header: { Text(g.title).sectionHeader() }
            }
            if app.hasMore {
                Color.clear.frame(height: 1).listRowBackground(Color.clear).onAppear { Task { await app.loadMore() } }
            }
            if app.conversations.isEmpty && app.listError == nil {
                Text(searching ? "No chats found." : "No chats yet.").font(.system(size: 14)).foregroundStyle(Color.inkFaint)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).tightRows()
        .refreshable { await app.reloadList() }
    }

    // Recent: one list, newest first, project chats included with their project's name.
    private var recentList: some View {
        List {
            ForEach(app.conversations) { c in
                chatRow(c, caption: c.projectId.flatMap { id in app.projects.first { $0.id == id }?.name })
            }
            if app.hasMore {
                Color.clear.frame(height: 1).listRowBackground(Color.clear).onAppear { Task { await app.loadMore() } }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).tightRows()
        .refreshable { await app.reloadList() }
    }

    private func projectRow(_ p: ProjectInfo) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                if openProjects.contains(p.id) { openProjects.remove(p.id) } else { openProjects.insert(p.id) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: openProjects.contains(p.id) ? "folder.fill" : "folder").font(.system(size: 14)).foregroundStyle(Color.inkMuted)
                Text(p.name).font(.system(size: 15)).foregroundStyle(Color.ink).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
        }
        .buttonStyle(.plain).rowStyle(selected: false)
    }

    private func chatRow(_ c: ConvSummary, caption: String? = nil) -> some View {
        let selected = selection == c.id
        return Button { selection = c.id } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.system(size: 15, weight: selected ? .medium : .regular)).foregroundStyle(Color.ink).lineLimit(1)
                if let sn = c.snippet { Text(sn).font(.system(size: 12)).foregroundStyle(Color.inkFaint).lineLimit(2) }
                else if let caption { Text(caption).font(.system(size: 12)).foregroundStyle(Color.inkFaint).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowStyle(selected: selected)
        .contextMenu {
            Button("Rename", systemImage: "pencil") { rename(c) }
            Button("Open in web view", systemImage: "safari") { openWeb(c) }
            Button("Delete", systemImage: "trash", role: .destructive) { delete(c) }
        }
        .swipeActions { Button(role: .destructive) { delete(c) } label: { Label("Delete", systemImage: "trash") } }
    }

    // Footer: who is signed in, and the settings.
    private var footer: some View {
        VStack(spacing: 0) {
            Divider().overlay(Color.line)
            Button { showSettings = true } label: {
                HStack(spacing: 10) {
                    Text(String(app.userName.prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.brand)
                        .frame(width: 30, height: 30).background(Color.brandSubtle, in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.userName.isEmpty ? "Account" : app.userName).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
                        Text(app.server?.name ?? "").font(.system(size: 12)).foregroundStyle(Color.inkFaint).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "gearshape").font(.system(size: 16)).foregroundStyle(Color.inkMuted)
                }
                .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

// MARK: - Pieces

extension View {
    func tightRows() -> some View {
        self.environment(\.defaultMinListRowHeight, 30).listSectionSpacing(.compact)
    }
    func rowStyle(selected: Bool) -> some View {
        self.listRowBackground(RoundedRectangle(cornerRadius: Radius.lg).fill(selected ? Color.selectedFill : Color.clear).padding(.horizontal, 8))
            .listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
    }
}

extension View {
    func sectionHeader() -> some View {
        self.font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkFaint).textCase(nil).padding(.leading, 6)
    }
}

struct SegmentedSwitch: View {
    let items: [SidebarMode]
    @Binding var selection: SidebarMode
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { m in
                Button { withAnimation(.easeOut(duration: 0.12)) { selection = m } } label: {
                    Text(m.rawValue).font(.system(size: 14, weight: selection == m ? .semibold : .regular))
                        .foregroundStyle(selection == m ? Color.ink : Color.inkMuted)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background { if selection == m { RoundedRectangle(cornerRadius: Radius.md).fill(Color.surface).liftedShadow() } }
                }.buttonStyle(.plain)
            }
        }
        .padding(3).background(Color.hoverFill, in: RoundedRectangle(cornerRadius: Radius.lg))
    }
}

struct DayGroup: Identifiable {
    let title: String
    let items: [ConvSummary]
    var id: String { title }

    static func groups(_ list: [ConvSummary]) -> [DayGroup] {
        let cal = Calendar.current, now = Date()
        func title(_ d: Date?) -> String {
            guard let d else { return "Earlier" }
            if cal.isDateInToday(d) { return "Today" }
            if cal.isDateInYesterday(d) { return "Yesterday" }
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
            if days < 7 { return "Previous 7 days" }
            if days < 30 { return "Previous 30 days" }
            return d.formatted(.dateTime.month(.wide).year())
        }
        // One group per title, in order of first appearance: a title is the group's identity.
        var order: [String] = [], byTitle: [String: [ConvSummary]] = [:]
        for c in list {
            let t = title(c.updated)
            if byTitle[t] == nil { order.append(t) }
            byTitle[t, default: []].append(c)
        }
        let out = order.map { DayGroup(title: $0, items: byTitle[$0] ?? []) }
        return out
    }
}

struct SettingsView: View {
    @ObservedObject var app: AppModel
    let openWeb: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue

    var body: some View {
        NavigationStack {
            Form {
                if let s = app.server {
                    Section("Server") {
                        Text(s.name)
                        Text(s.address.absoluteString).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Appearance") {
                    Picker("Theme", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.label).tag($0.rawValue) } }.pickerStyle(.segmented)
                }
                Section("More") {
                    Button("Resources") { dismiss(); openWeb("/resources") }
                    Button("Account settings") { dismiss(); openWeb("/settings") }
                }
                Section {
                    Button("Sign out", role: .destructive) { Task { await app.signOut(); dismiss() } }
                    Button("Change server", role: .destructive) { Task { await app.changeServer(); dismiss() } }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}
