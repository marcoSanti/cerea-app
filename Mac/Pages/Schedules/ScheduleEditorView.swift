import CereaCore
import SwiftUI

/// Making or changing a schedule: what it runs and where, the prompt, and the timetable.
struct ScheduleEditorView: View {
    let store: MacStore
    let model: SchedulesModel
    @Bindable var editor: ScheduleEditorModel

    @State private var choosingChat = false
    @State private var choosingZone = false
    /// Chats the server found for the words, beyond those listed here.
    @State private var found: [ChatRowState] = []
    @State private var search: Task<Void, Never>? = nil

    private var draft: ScheduleDraft { editor.draft }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                head
                ResourceFormField(title: L("Name")) {
                    TextField(L("Nightly test run"), text: $editor.draft.name).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Name"))
                }
                if editor.chooseKind {
                    ResourceFormField(title: L("What it runs")) {
                        Picker(L("What it runs"), selection: $editor.draft.kind) {
                            Text(L("A chat")).tag(ScheduleKind.chat)
                            Text(L("A coding agent")).tag(ScheduleKind.agent)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                if draft.kind == .chat { chat } else { agent }
                ResourceFormField(title: L("Prompt")) {
                    ResourceTextArea(label: L("Prompt"), text: $editor.draft.prompt, height: 110)
                }
                timetable
                buttons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .task { await editor.load() }
        .onChange(of: draft.kind) { _, kind in
            if kind == .agent && editor.computers.isEmpty { Task { await editor.loadComputers() } }
        }
        .sheet(isPresented: $choosingChat) { chatChooser }
        .sheet(isPresented: $choosingZone) { zoneChooser }
        .onDisappear { search?.cancel() }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 6) {
            ResourceBackButton(title: L("All Schedules"), asks: editor.unsaved) { model.showList() }
            Text(verbatim: editor.editing == nil ? L("New Schedule") : L("Edit Schedule")).textFont(17, .semibold)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: draft.kind == .chat ? L("Sends a prompt to one of your chats, on a timetable.")
                    : L("Sends a prompt to a session on one of your computers, on a timetable."))
                .textFont(12).foregroundStyle(Color.inkMuted)
            ScheduleMadeBy(store: store, creator: editor.editing?.createdBy)
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: A chat

    private var chat: some View {
        VStack(alignment: .leading, spacing: 12) {
            ResourceFormField(title: L("Where it runs"), help: chatHelp) {
                Picker(L("Where it runs"), selection: $editor.draft.chatMode) {
                    Text(L("One of your chats")).tag(ScheduleChatMode.continue)
                    Text(L("A new chat each time")).tag(ScheduleChatMode.new)
                    Text(L("A dedicated chat for this schedule")).tag(ScheduleChatMode.dedicated)
                }
                .labelsHidden().fixedSize()
            }
            if draft.chatMode == .continue {
                ResourceFormField(title: L("Chat")) {
                    Button(draft.conversationID.isEmpty ? L("Choose a Chat…")
                            : draft.chatTitle.isEmpty ? chatName(draft.conversationID) : draft.chatTitle) {
                        found = []
                        choosingChat = true
                    }
                    .buttonStyle(AppButtonStyle()).lineLimit(1)
                }
            } else if draft.templateChatID != nil {
                let title = draft.chatTitle
                note(L("The new chats use the same model and project as “\(title)”."))
            } else {
                ResourceFormField(title: L("Model")) {
                    Picker(L("Model"), selection: $editor.draft.model) {
                        Text(L("Choose a model")).tag("")
                        ForEach(editor.chatModels) { Text(verbatim: $0.name).tag($0.id) }
                        if !draft.model.isEmpty && !editor.chatModels.contains(where: { $0.id == draft.model }) {
                            Text(verbatim: draft.model).tag(draft.model)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            ResourceFormField(title: L("Tools needing approval"),
                              help: draft.chatPermission == .allow
                                ? L("Such tools run as they would for you under your approval setting. Content the run reads can try to steer them, so choose this only for work you trust.")
                                : L("Tools that need your approval are refused: nobody is there to approve them.")) {
                if editor.mayAllow {
                    Picker(L("Tools needing approval"), selection: $editor.draft.chatPermission) {
                        Text(L("Ask")).tag(SchedulePermission.ask)
                        Text(L("Allow")).tag(SchedulePermission.allow)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                } else {
                    note(L("Your approval setting is manual, so a schedule cannot be set to Allow."))
                }
            }
            note(L("Nobody is watching a scheduled run. It can search the web, fetch pages and work with documents, but it cannot run Python in your browser or ask you a question."))
            if editor.grantMissing {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Background access is not available")).textFont(12, .semibold)
                    Text(L("A scheduled chat runs when you are not signed in, so it needs the background access your sign-in gives. Sign in again on the web to get it."))
                        .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                    Button(L("Sign In on the Web")) { store.actions.openLink(model.context.client.webPage("login")) }
                        .buttonStyle(AppButtonStyle())
                }
                .padding(10).card(radius: Radius.md)
            }
        }
    }

    private var chatHelp: String {
        switch draft.chatMode {
        case .continue: L("Each run posts the prompt into the chat and the assistant answers there.")
        case .new: L("Each run starts a fresh chat with the same prompt and model.")
        case .dedicated: L("The first run creates a chat named after the schedule; every later run posts into it.")
        }
    }

    private func chatName(_ id: String) -> String {
        store.sidebar.chats.first { $0.id == id }?.title ?? L("The chosen chat")
    }

    private var chatChooser: some View {
        SearchChooser(placeholder: L("Search your chats…"), nothing: L("Nothing matches."),
                      rows: { query in
                          let listed = Set(store.sidebar.chats.map(\.id))
                          let all = store.sidebar.chats + found.filter { !listed.contains($0.id) }
                          return QuickSearch.ranked(all, query, title: \.title, detail: { _ in nil })
                              .prefix(100).map { ChooserRow(id: $0.id, title: $0.title, checked: $0.id == draft.conversationID) }
                      },
                      choose: { row in
                          editor.draft.conversationID = row.id
                          editor.draft.chatTitle = row.title
                          choosingChat = false
                      },
                      cancel: { choosingChat = false }, typed: ask)
    }

    private func ask(_ words: String) {
        search?.cancel()
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2 else { return }
        let context = model.context
        search = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  case .success(let page)? = await context.attempt({ try await context.client.conversations(search: words, content: false) }),
                  !Task.isCancelled else { return }
            found = page.items.filter { $0.archivedAt == nil }.map(ChatRowState.init)
        }
    }

    // MARK: An agent

    @ViewBuilder private var agent: some View {
        if editor.needsSignIn {
            ScheduleSignIn { Task { await editor.signInAgain() } }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                computer
                if draft.makesWorkspace {
                    ResourceFormField(title: L("Directory on the computer"),
                                      help: L("Created when you save. The computer must allow this directory.")) {
                        TextField(L("/home/you/checkouts/myrepo"), text: $editor.draft.newPath)
                            .textFieldStyle(.roundedBorder).accessibilityLabel(L("Directory on the computer"))
                    }
                    ResourceFormField(title: L("Title (optional)")) {
                        TextField("", text: $editor.draft.newTitle).textFieldStyle(.roundedBorder)
                            .accessibilityLabel(L("Title (optional)"))
                    }
                }
                session
                how
            }
        }
    }

    private var computer: some View {
        VStack(alignment: .leading, spacing: 12) {
            ResourceFormField(title: L("Computer")) {
                Picker(L("Computer"), selection: Binding(
                    get: { draft.computer }, set: { id in Task { await editor.choose(computer: id) } })) {
                    Text(L("Choose a computer")).tag("")
                    ForEach(editor.computers) { machine in
                        Text(verbatim: machine.name + " · " + (machine.online ? L("online") : L("offline"))).tag(machine.id)
                    }
                    if !draft.computer.isEmpty && !editor.computers.contains(where: { $0.id == draft.computer }) {
                        Text(verbatim: editor.editing?.target.agent?.names?.computer ?? draft.computer).tag(draft.computer)
                    }
                }
                .labelsHidden().fixedSize()
            }
            ResourceFormField(title: L("Workspace")) {
                HStack(spacing: 8) {
                    Picker(L("Workspace"), selection: Binding(
                        get: { draft.workspace }, set: { id in Task { await editor.choose(workspace: id) } })) {
                        Text(L("Choose a workspace")).tag("")
                        ForEach(editor.workspaces) { Text(verbatim: $0.name).tag($0.id) }
                        if !draft.workspace.isEmpty && !draft.makesWorkspace
                            && !editor.workspaces.contains(where: { $0.id == draft.workspace }) {
                            Text(verbatim: draft.workspaceName.isEmpty ? draft.workspace : draft.workspaceName)
                                .tag(draft.workspace)
                        }
                        if editor.computerOnline || draft.makesWorkspace {
                            Text(L("New workspace…")).tag(ScheduleDraft.newWorkspace)
                        }
                    }
                    .labelsHidden().fixedSize().disabled(draft.computer.isEmpty)
                    if editor.loadingComputer { ProgressView().controlSize(.small) }
                }
            }
            if !draft.computer.isEmpty && !editor.computerOnline && !editor.computers.isEmpty {
                note(L("This computer is offline, so its workspaces cannot be listed now. The schedule can still be saved; each run is recorded as missed until it is back."))
            }
            ProblemLine(problem: editor.computerProblem)
        }
    }

    private var session: some View {
        ResourceFormField(title: L("Session"),
                          help: draft.session.isEmpty ? L("Each run starts a session titled “name · date” in this workspace.")
                            : L("Every run goes to this one session; its mode, model and permission setting are set to the ones below.")) {
            Picker(L("Session"), selection: Binding(get: { draft.session }, set: { editor.choose(session: $0) })) {
                Text(L("A new session each run")).tag("")
                ForEach(editor.sessions) { Text(verbatim: $0.name).tag($0.id) }
                if !draft.session.isEmpty && !editor.sessions.contains(where: { $0.id == draft.session }) {
                    Text(verbatim: draft.sessionName.isEmpty ? draft.session : draft.sessionName).tag(draft.session)
                }
            }
            .labelsHidden().fixedSize().disabled(draft.makesWorkspace || draft.workspace.isEmpty)
        }
    }

    private var how: some View {
        VStack(alignment: .leading, spacing: 12) {
            ResourceFormField(title: L("Agent mode")) {
                Picker(L("Agent mode"), selection: $editor.draft.mode) {
                    Text(L("Default (plan)")).tag("")
                    ForEach(editor.modes) { Text(verbatim: $0.name).tag($0.id) }
                    if !draft.mode.isEmpty && !editor.modes.contains(where: { $0.id == draft.mode }) {
                        Text(verbatim: draft.mode).tag(draft.mode)
                    }
                }
                .labelsHidden().fixedSize()
            }
            ResourceFormField(title: L("Model")) {
                Picker(L("Model"), selection: $editor.draft.agentModel) {
                    Text(L("The computer's default")).tag("")
                    ForEach(editor.agentModels) { Text(verbatim: $0.name).tag($0.id) }
                    if !draft.agentModel.isEmpty && !editor.agentModels.contains(where: { $0.id == draft.agentModel }) {
                        Text(verbatim: draft.agentModel).tag(draft.agentModel)
                    }
                }
                .labelsHidden().fixedSize()
            }
            ResourceFormField(title: L("Permission mode"), help: permissionHelp) {
                Picker(L("Permission mode"), selection: $editor.draft.permission) {
                    Text(L("Plan")).tag(SchedulePermission.deny)
                    Text(L("Ask")).tag(SchedulePermission.ask)
                    Text(L("Auto")).tag(SchedulePermission.allow)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }

    private var permissionHelp: String {
        switch draft.permission {
        case .deny: L("The agent can read but is refused anything that changes or runs.")
        case .ask: L("Nobody is watching a scheduled run. On Ask it stops at its first approval and waits. Choose Auto to wait less often: depending on your settings, some actions can still come to you.")
        case .allow: L("Auto: each kind of action runs, goes to your reviewer or comes to you, as you set in Resources, Agents. Actions that are always refused stay refused.")
        }
    }

    // MARK: When

    private var timetable: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("When")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            ResourceFormField(title: L("Repeats")) {
                Picker(L("Repeats"), selection: $editor.draft.repeats) {
                    Text(L("Every N hours")).tag(RecurrenceKind.hours)
                    Text(L("Every day")).tag(RecurrenceKind.daily)
                    Text(L("Weekdays")).tag(RecurrenceKind.weekdays)
                    Text(L("Every week")).tag(RecurrenceKind.weekly)
                    Text(L("Advanced (cron expression)")).tag(RecurrenceKind.cron)
                }
                .labelsHidden().fixedSize()
            }
            switch draft.repeats {
            case .hours:
                ResourceFormField(title: L("Every how many hours")) {
                    TextField("4", text: $editor.draft.everyHours).textFieldStyle(.roundedBorder).frame(width: 80)
                        .accessibilityLabel(L("Every how many hours"))
                }
            case .daily, .weekdays:
                time
            case .weekly:
                ResourceFormField(title: L("Day")) {
                    Picker(L("Day"), selection: $editor.draft.weekday) {
                        ForEach(0..<7, id: \.self) { Text(verbatim: ScheduleWords.weekday($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                time
            case .cron:
                ResourceFormField(title: L("Cron expression"),
                                  help: L("Five fields: minute hour day-of-month month day-of-week. At least 15 minutes between runs.")) {
                    TextField("0 9 * * 1-5", text: $editor.draft.cron).textFieldStyle(.roundedBorder)
                        .textFont(13, design: .monospaced).frame(maxWidth: 240)
                        .accessibilityLabel(L("Cron expression"))
                }
            }
            ResourceFormField(title: L("Time zone")) {
                Button(draft.timezone) { choosingZone = true }.buttonStyle(AppButtonStyle())
                    .accessibilityLabel(L("Time zone: \(draft.timezone)"))
            }
            ResourceFormField(title: L("Stop after (runs)"),
                              help: L("Switches the schedule off once it has run this many times. Leave empty to run for ever; Run now does not count.")) {
                TextField(L("For ever"), text: $editor.draft.stopAfter).textFieldStyle(.roundedBorder).frame(width: 110)
                    .accessibilityLabel(L("Stop after (runs)"))
            }
            Toggle(L("Enabled"), isOn: $editor.draft.enabled).toggleStyle(.switch).controlSize(.small)
            preview
        }
        .task(id: timetableKey) { await editor.refreshPreview() }
    }

    private var timetableKey: String {
        [draft.repeats.rawValue, draft.everyHours, draft.at, String(draft.weekday), draft.cron, draft.timezone]
            .joined(separator: "|")
    }

    private var time: some View {
        ResourceFormField(title: L("At")) {
            DatePicker(L("At"), selection: Binding(get: {
                let parts = draft.at.split(separator: ":").compactMap { Int($0) }
                return Calendar.current.date(bySettingHour: parts.first ?? 9, minute: parts.count > 1 ? parts[1] : 0,
                                             second: 0, of: Date()) ?? Date()
            }, set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                editor.draft.at = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
            .labelsHidden().fixedSize()
        }
    }

    @ViewBuilder private var preview: some View {
        if let found = editor.preview {
            VStack(alignment: .leading, spacing: 2) {
                let zone = draft.timezone
                Text(L("Next runs (\(zone))")).textFont(12, .semibold)
                ForEach(found.next, id: \.self) { time in
                    Text(verbatim: ScheduleWords.when(time, zone: zone)).textFont(12).foregroundStyle(Color.inkMuted)
                }
            }
        } else if let problem = editor.previewProblem {
            ProblemLine(problem: problem)
        } else {
            note(L("Working out the next runs…"))
        }
    }

    private var zoneChooser: some View {
        SearchChooser(placeholder: L("Search time zones…"), nothing: L("Nothing matches."),
                      rows: { query in
                          let all = ["UTC"] + TimeZone.knownTimeZoneIdentifiers.filter { $0 != "UTC" }
                          return QuickSearch.ranked(all, query, title: { $0 }, detail: { _ in nil })
                              .prefix(200).map { ChooserRow(id: $0, title: $0, checked: $0 == draft.timezone) }
                      },
                      choose: { row in
                          editor.draft.timezone = row.id
                          choosingZone = false
                      },
                      cancel: { choosingZone = false })
    }

    // MARK: Saving

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = editor.problem {
                Label(ScheduleWords.problem(problem), systemImage: "exclamationmark.triangle")
                    .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
            ProblemLine(problem: editor.failure)
            HStack(spacing: 8) {
                Button(editor.editing == nil ? L("Create Schedule") : L("Save Changes")) {
                    Task { await editor.save() }
                }
                .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut("s", modifiers: .command)
                .disabled(editor.saving)
                Button(L("Cancel")) { model.showList() }.buttonStyle(AppButtonStyle()).disabled(editor.saving)
                if editor.saving { ProgressView().controlSize(.small) }
            }
        }
    }
}
