import CereaCore
import Foundation
import Observation
import SwiftUI

/// Where the app keeps its choices: its own defaults, or a run's own in debug builds.
enum AppDefaults {
    nonisolated(unsafe) static var current = UserDefaults.standard
}

/// What the screens ask for. An adapter fills these; the views only call them.
struct MacActions {
    var submitServer: (String) -> Void = { _ in }
    var trustCertificate: () -> Void = {}
    var cancelSetup: () -> Void = {}
    var reopenSignIn: () -> Void = {}
    var cancelSignIn: () -> Void = {}
    var signOut: () -> Void = {}
    var changeServer: () -> Void = {}
    var switchAccount: () -> Void = {}

    var open: (String?) -> Void = { _ in }              // nil: a new chat
    var rename: (String, String) -> Void = { _, _ in }
    var move: (String, String?) -> Void = { _, _ in }   // to a project, or out of one
    /// With what becomes of the sessions the chat started.
    var delete: (String, SessionsDecision) -> Void = { _, _ in }
    /// The chat is deleted or being deleted.
    var chatDeleted: (String) -> Bool = { _ in false }
    var reload: () -> Void = {}
    var loadMoreChats: () -> Void = {}
    var regenerateTitle: (String) -> Void = { _ in }
    /// Opens a chat at a message a search found.
    var reveal: (String, String) -> Void = { _, _ in }
    /// One thing done to several chats; the answer is the ids it failed for.
    var act: (ChatAction, [String], SessionsDecision, @escaping ([String]) -> Void) -> Void = { _, _, _, done in done([]) }
    var search: (String) -> Void = { _ in }
    var dismissNotice: () -> Void = {}
    var openFile: (String) -> Void = { _ in }         // file or image id
    var saveFile: (String) -> Void = { _ in }
    /// The panel's files: fetched into the app's own folder (marked as from the internet) and kept
    /// read only; saved where the user chooses; copied for dragging out and sharing.
    var fetch: (LiveFile) async -> URL? = { _ in nil }
    var saveLive: (LiveFile) -> Void = { _ in }
    /// The server's PDF of an Office file. Nil when there is nothing to say.
    var officePreview: (OfficePreview.Request) async -> OfficePreview.Answer? = { _ in nil }
    var saveData: (String, Data) -> Void = { _, _ in }
    var copyData: (String, Data) -> URL? = { _, _ in nil }
    var copyFile: (String, URL) -> URL? = { _, _ in nil }
    /// Something was saved into the chat.
    var reread: () -> Void = {}
    var notificationsChanged: () -> Void = {}
    var loadEarlier: () -> Void = {}

    /// False when it was not taken: the draft stays. The attachments are in `composer`.
    var send: (String) -> Bool = { _ in true }
    /// A message the app wrote: what the user is writing stays.
    var sendBare: (String) -> Bool = { _ in true }
    var stop: () -> Void = {}
    /// "Stop and send": false when it was not taken.
    var stopAndSend: (String) -> Bool = { _ in false }
    var editWaiting: (String) -> Void = { _ in }        // waiting message id
    var cancelWaiting: (String) -> Void = { _ in }
    var retry: (String) -> Void = { _ in }              // message id
    /// False when it was not taken: the editor keeps the words.
    var edit: (String, String) -> Bool = { _, _ in true } // message id, new text
    var showBranch: (String, Int) -> Void = { _, _ in } // message id, -1 or +1
    /// Ask id, action id, and the values of its fields.
    var answer: (String, String, [String: [String]]) -> Void = { _, _, _ in }

    var selectModel: (String) -> Void = { _ in }
    var selectEffort: (String) -> Void = { _ in }
    var toggleConnector: (String) -> Void = { _ in }
    var attach: ([URL]) -> Void = { _ in }              // files only
    var attachData: (Data, String) -> Void = { _, _ in } // pasted picture, file name
    var removeAttachment: (String) -> Void = { _ in }

    var openLink: (URL) -> Void = { _ in }
    /// For a link into the app: the branch that holds a message, and the model of a new chat.
    var showLinkedBranch: (_ message: String, _ chat: String) -> Void = { _, _ in }
    /// Lists a message of the rail that is on a page not shown yet.
    var revealRail: (String) -> Bool = { _ in false }
    var railAnswer: (String) -> String = { _ in "" }
    var selectLinkedModel: (String) -> Bool = { _ in true }
    var openSystemNotifications: () -> Void = {}
    /// One notification now, to see that they arrive.
    var testNotification: () -> Void = {}

    var readLoginItem: () -> Void = {}
    var setStartAtLogin: (Bool) -> Void = { _ in }
    var openLoginItems: () -> Void = {}

    // What agent sessions need of the Mac; the rest goes to `MacStore.agentsActions`.
    var attachToSession: ([URL], AgentRef) -> Void = { _, _ in }
    var attachDataToSession: (Data, String, AgentRef) -> Void = { _, _, _ in } // pasted picture, file name
    var signInAgain: () -> Void = {}
    /// The web interface's page for agents.
    var openAgentsOnTheWeb: () -> Void = {}
}

/// A session's title being edited, in the list or under "Computers": the same session can be in both.
struct SessionRename: Equatable {
    var ref: AgentRef
    var inComputers: Bool
}

/// What is chosen and typed in a question, by field id.
struct AnswerDraft: Equatable {
    var chosen: [String: Set<String>] = [:]
    var typed: [String: String] = [:]
    /// Which question is in view when they are asked one at a time, and whether it is minimized.
    var step = 0
    var folded = false
}

/// The state of the window, observed by the views.
@Observable
final class MacStore {
    var phase: Phase = .signedIn {
        didSet { if phase == .signedIn, oldValue != .signedIn { keyboard.screenAppeared() } }
    }
    var connection: Connection = .online
    var account = AccountState(name: "", server: "")
    var sidebar = SidebarState()
    var transcript = TranscriptState() {
        didSet {
            summarize()
            summarizeActivity()
            openNewArtifact()
            watchSessionCards()
        }
    }
    var sessionCards = SessionCards()
    var composer = ComposerState()
    @ObservationIgnored var chatActions = ChatActions()
    /// The tools' pages of the chat on screen.
    @MainActor var apps: McpAppViews {
        if let madeApps { return madeApps }
        let made = McpAppViews()
        madeApps = made
        return made
    }
    @ObservationIgnored private var madeApps: McpAppViews?
    /// A helper's transcript read over the chat.
    var shownWork: ShownWork?
    /// The folds of "In This Chat": closed at first, and again for another chat.
    var panelCompletedShown = false
    var panelArchivedShown = false
    /// For the pictures: the helpers and tasks "In This Chat" lists without a server.
    var sampleChatWork: ChatWorkList?
    /// The list of everything that waits for the user; the samples fill it themselves.
    var waitingShown = false
    var sampleWaiting: [WaitingItem]?
    /// Where the caret of the chat's message field is (UTF-16), for spoken words.
    @ObservationIgnored var composerCaret = Int.max
    /// For the pictures: what the transcript sheet shows without a server.
    var sampleWork: WorkTranscriptState?
    /// For the pictures: the message box as while speaking.
    var sampleDictating = false
    /// Sample screens: a page that failed, and a picture of a page being marked.
    @ObservationIgnored var sampleProblems: PageProblems?
    @ObservationIgnored var sampleMarking = false
    /// Pictures hold the working ridge at one time, or as with Reduce Motion.
    var sampleRidge: Double?
    var sampleStill = false
    var starters: [StarterState] = []
    var notifications = NotificationSettings() {
        didSet { if notifications != oldValue { actions.notificationsChanged() } }
    }
    var notice: NoticeState? = nil
    /// A message of the window's own, such as why a dropped folder was not attached.
    var hint: String? = nil
    /// A card opened while the messages it depends on were still missing.
    var awaitedCard: AwaitedCard? = nil
    struct AwaitedCard: Equatable { var id: String, artifact: String }
    /// The side panel's artifact or file, before anything else there.
    var panel: PanelContent? = nil {
        didSet {
            if panel == nil { artifactFills = false }
            if let awaitedCard, panel != oldValue, panel != .artifact(awaitedCard.artifact, version: nil) { self.awaitedCard = nil }
            panelBack.note(from: oldValue, to: panel, same: { $0.shows(sameAs: $1) })
            // Also where the panel is taken away, as by another chat: the edit of a document is
            // saved, that of a file is kept.
            if panel != oldValue {
                // The dialog for a link was about what was there.
                sharing = nil
                if !keepingEdit {
                    endEditing(saving: true)
                    resumeEditing()
                }
            }
        }
    }
    /// What the panel showed before, for its Back button.
    var panelBack = BackStack<PanelContent>()
    /// The panel has the whole pane, not a side of it.
    var artifactFills = false
    /// The dialog for a public link, while it is up.
    var sharing: ShareRequest? = nil
    /// The edit in the panel, if one is made.
    var editor: DocumentEditor?
    /// The changed file in the panel, if one is edited (a PDF).
    var fileEdit: FileEdit?
    /// The question before a changed file is left.
    let leaving = LeaveQuestion()
    /// The panel moves on and the edit of the file stays: the saved version of an attached file.
    @ObservationIgnored var keepingEdit = false
    /// Edits left behind that are not saved yet.
    @ObservationIgnored let unsavedEdits = UnsavedEdits()
    /// Leaving an edit that could not be saved: the user is asked first.
    var discardAsked = false
    @ObservationIgnored var panelAfterDiscard: PanelContent?
    /// Sample screens: what a server would offer.
    @ObservationIgnored var samplePanel = false
    /// The window is wide enough for the panel to open by itself.
    @ObservationIgnored var roomForPanel = true
    @ObservationIgnored var autoOpen = AutoOpen()

    /// Before the user goes elsewhere: false when the question about a changed file is up, and
    /// `then` runs after the answer.
    func mayLeaveFile(_ then: @escaping @MainActor () -> Void) -> Bool {
        MainActor.assumeIsolated { leaving.ask(fileEdit, then: then) }
    }

    /// The keyboard may have been in the panel: it goes back to the message.
    @MainActor func closePage() {
        present(nil)
        focusComposer += 1
    }
    /// A page instead of the chat or session: all chats, a project, the tools and so on. The chat
    /// under it stays chosen and comes back with "Write a Message".
    var page: AppPage? {
        get { shownPage }
        set {
            guard newValue != shownPage else { return }
            if newValue != nil, !mayLeaveFile({ [weak self] in self?.page = newValue }) { return }
            // Without a page the chat under it is there again, or a session just started on it.
            goes(to: newValue.map(VisitedPlace.page) ?? openHead.map { .session($0.ref) } ?? .chat(selection))
            shownPage = newValue
            pairingShown = false
            if newValue != nil { pageOpened() }
        }
    }
    /// The page makes room for a chat or session, which is where the window goes.
    func putPageAway() {
        guard shownPage != nil else { return }
        shownPage = nil
        pairingShown = false
    }
    /// Where the window has been, for Back and Forward.
    var visits = VisitHistory(VisitedPlace.chat(nil))
    /// Back or Forward is what moves the window.
    @ObservationIgnored var retracing = false
    private var shownPage: AppPage? = nil
    @ObservationIgnored var pendingLink: URL?
    /// What the pages work with; another one for each sign-in.
    var pages: PageContext? {
        didSet {
            guard pages !== oldValue else { return }
            page = nil
            visits = VisitHistory(.chat(selection))
            waitingShown = false
            resourceView.forget()
            computerAgentsForm = nil
            MainActor.assumeIsolated {
                // Another sign-in, also on the same server: no page of the last one stays.
                madeApps?.closeAll()
                code.reset()
                // After what a sign-in sets up: a link that came before it.
                if let url = pendingLink, pages != nil { Task { @MainActor in openLink(url) } }
            }
        }
    }
    /// What is open and typed on the Resources pages.
    let resourceView = ResourceViewState()
    /// What is open of the screens about code on computers.
    let code = CodeUI()
    /// A new chat gets its id from the server after it starts: the views keep their state.
    var renamedChats: [String: String] = [:]
    /// This computer, as the engine sees it. What the user does there goes to `computerActions`.
    var computer = ComputerState()
    @ObservationIgnored weak var computerActions: (any ComputerActions)?
    /// "Sign In Again" there: what the user asked for goes on after it.
    @ObservationIgnored var signInForComputer: () -> Void = {}
    var computerLogOpen = false
    /// The choices for coding agents while their sheet is open.
    var computerAgentsForm: ComputerCoding.Options?
    /// Agent sessions, as the engine sees them. What the user does there goes to `agentsActions`.
    var agents = AgentsViewState() {
        didSet {
            agentsChanged(oldValue)
            summarizeActivity()
        }
    }
    /// The sessions on screen and the Changes, apart from the lists: a session that works grows many
    /// times a second, and the sidebar and the menu bar must not follow every word.
    var agentSession: SessionState? {
        didSet {
            let head = agentSession.map(SessionHead.init)
            if openHead != head { openHead = head }
        }
    }
    var agentBeside: SessionState? {
        didSet {
            let head = agentBeside.map(SessionHead.init)
            if besideHead != head { besideHead = head }
        }
    }
    var agentChanges: AgentChanges?
    private(set) var openHead: SessionHead? {
        didSet { openSessionChanged(oldValue) }
    }
    private(set) var besideHead: SessionHead?
    @ObservationIgnored weak var agentsActions: (any AgentsActions)?
    /// The "Computers" section of the sidebar: closed until the user opens it.
    var computersOpen = false {
        didSet { if persists, computersOpen != oldValue { AppDefaults.current.set(computersOpen, forKey: "computersOpen") } }
    }
    /// Those closed in it, each open at first: a computer's id, or its id, "/" and a folder's.
    var closedComputers: Set<String> = [] {
        didSet { if persists, closedComputers != oldValue { AppDefaults.current.set(closedComputers.sorted(), forKey: "closedComputers") } }
    }
    /// Sessions whose nested rows are all shown.
    var openSessionChildren: Set<AgentRef> = []
    /// Sub-agents are listed under their sessions unless the user hides them.
    var showSubagents = true {
        didSet { if persists, showSubagents != oldValue { AppDefaults.current.set(!showSubagents, forKey: "hideSubagents") } }
    }
    var renamingSession: SessionRename? = nil
    var confirmingSessionDelete: AgentRef? = nil
    /// The first message of the new-session sheet.
    var startText = ""
    /// As `toBottom`, for the session in the window and the one beside a chat.
    var sessionToBottom = 0
    var besideToBottom = 0
    var focusBeside = 0
    @ObservationIgnored var servedBesideFocus = 0
    var loginItem = LoginItemState.off
    /// macOS didn't accept the last change; `loginItem` still says what is true.
    var loginItemRefused = false
    var about = AboutState(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "", project: URL(string: "https://github.com/marcoSanti/cerea-app")!)

    /// nil is a new chat.
    var selection: String? {
        didSet {
            if oldValue != selection {
                // A new chat that got its id is the same chat.
                if oldValue == nil || renamedChats[selection ?? ""] != oldValue { find.close() }
                editing = nil
                instructionsShown = false
                panel = nil
                panelCompletedShown = false
                panelArchivedShown = false
                autoOpen = AutoOpen()
                hint = nil
                MainActor.assumeIsolated { madeApps?.closeAll() }
                summarizeActivity()
                if persists { AppDefaults.current.set(selection, forKey: "selectedChat") }
            }
        }
    }
    var drafts = Drafts() {
        didSet {
            if persists, drafts != oldValue { AppDefaults.current.set(try? JSONEncoder().encode(drafts), forKey: "drafts") }
        }
    }
    var search = "" {
        didSet { if search != oldValue { actions.search(search) } }
    }
    /// The chat whose title is being edited in the sidebar.
    var renaming: String? = nil
    var confirmingDelete: String? = nil
    /// Several chats chosen in the sidebar, or none.
    var picked = RowSelection()
    /// The title is being edited in the row under its project, not in the list.
    var renamingInFolder = false
    /// Chats to delete, and chats that leave their project when archived: asked about first.
    var deletingChats: [ChatRowState]? = nil
    var archivingChats: [ChatRowState]? = nil
    /// ⌘K.
    var paletteShown = false
    /// The tab "All Chats" is asked to open with.
    var chatsTab: ChatsModel.Tab? = nil
    /// A message the transcript is to scroll to, once it is there.
    var scrollTarget: String? = nil
    /// The mark whose preview the pictures show.
    var sampleRail: Int? = nil
    /// ⌘F in the chat.
    let find = TranscriptFind()
    /// The chat's instructions are being read.
    var instructionsShown = false
    /// The user message being edited in place, and its new words. Here, not in the row, which may
    /// be thrown away while scrolled out of sight.
    var editing: String? = nil
    var editText = ""
    var answers: [String: AnswerDraft] = [:]
    var folds = Folds()
    /// The "Projects" branch of the sidebar and the projects in it: closed until the user opens them.
    var projectsOpen = false {
        didSet { if persists, projectsOpen != oldValue { AppDefaults.current.set(projectsOpen, forKey: "projectsOpen") } }
    }
    var openProjects: Set<String> = [] {
        didSet { if persists, openProjects != oldValue { AppDefaults.current.set(openProjects.sorted(), forKey: "openProjects") } }
    }
    var columns = NavigationSplitViewVisibility.automatic

    /// Kept apart from the transcript, so that the menu bar does not follow every word of a reply.
    private(set) var lastReply: String?
    private(set) var lastReplyHasText = false
    private(set) var hasOpenAsk = false

    // Counters the views watch, so a menu command can reach them.
    var focusComposer = 0 {
        didSet {
            page = nil
            keyboard.asked()
        }
    }
    @ObservationIgnored var keyboard = ComposerKeyboard()
    /// The last request the composer answered: one made before it appeared is still due.
    @ObservationIgnored var servedComposerFocus = 0
    var focusSearch = 0
    var toBottom = 0

    /// Only for pictures: the message whose hover actions are shown.
    var hovered: String? = nil
    /// Only for pictures: files are being dragged over the chat.
    var dropTargeted = false
    var settingsTab = SettingsTab.general
    /// The commands that pair a computer for agents are on screen.
    var pairingShown = false

    @ObservationIgnored var actions = MacActions()
    @ObservationIgnored var persists = false

    var selectedRow: ChatRowState? { selection.flatMap(row(of:)) }

    /// A chat's row: the listed one, or the open chat's when it is archived or not loaded in the list.
    func row(of id: String) -> ChatRowState? {
        sidebar.chats.first { $0.id == id } ?? (sidebar.open?.id == id ? sidebar.open : nil)
    }

    private func summarize() {
        let reply = transcript.messages.last { $0.role == .assistant }
        if lastReply != reply?.id { lastReply = reply?.id }
        let text = reply.map { !$0.text.isEmpty } ?? false
        if lastReplyHasText != text { lastReplyHasText = text }
        let asking = transcript.messages.contains { $0.blocks.contains { $0.openAsk != nil } }
        if hasOpenAsk != asking { hasOpenAsk = asking }
    }

    /// What works or waits in the chat on screen, for its toolbar button. Assigned only when it
    /// differs: the transcript changes at each streamed update.
    private(set) var chatActivity = ChatActivity()

    private func summarizeActivity() {
        var found = ChatActivity()
        if let chat = selection, transcript.chat == chat {
            if agents.hidden {
                found = ChatActivity(own: transcript.work)
            } else {
                let states = transcript.sessions.compactMap { agents.chatSessions[$0.ref]?.state }
                found = ChatActivity(own: transcript.work, sessions: states,
                                     mark: agents.chatMarks[chat] ?? AgentRow.Mark.none)
            }
        }
        if chatActivity != found { chatActivity = found }
    }

    /// Try Again and Edit: not while a reply is written, something waits for an answer, or offline.
    var canRevise: Bool { connection == .online && !composer.streaming && !hasOpenAsk }

    func restore() {
        persists = false
        if let data = AppDefaults.current.data(forKey: "drafts"), let saved = try? JSONDecoder().decode(Drafts.self, from: data) {
            drafts = saved
        }
        let last = AppDefaults.current.string(forKey: "selectedChat")
        computersOpen = AppDefaults.current.bool(forKey: "computersOpen")
        closedComputers = Set(AppDefaults.current.stringArray(forKey: "closedComputers") ?? [])
        projectsOpen = AppDefaults.current.bool(forKey: "projectsOpen")
        openProjects = Set(AppDefaults.current.stringArray(forKey: "openProjects") ?? [])
        showSubagents = !AppDefaults.current.bool(forKey: "hideSubagents")
        persists = true
        drafts.recover()
        // A chat that was still being made when the app quit is not there.
        guard let last, !last.hasPrefix("new-") else { return }
        // With a server, the list isn't there yet: the adapter opens it once it is signed in.
        if sidebar.phase == .loading { selection = last }
        else if sidebar.chats.contains(where: { $0.id == last }) { select(last) }
    }

    func select(_ id: String?) {
        if id != selection, !mayLeaveFile({ [weak self] in self?.select(id) }) { return }
        goes(to: .chat(id))
        putPageAway()
        picked.clear()
        leaveSession()
        // The panel belongs to the chat that started its session.
        if let beside = besideHead, beside.chatID != id { closeBeside() }
        selection = id
        actions.open(id)
    }

    func newChat() {
        if selection != nil, !mayLeaveFile({ [weak self] in self?.newChat() }) { return }
        select(nil)
        focusComposer += 1
    }

    /// The server's answer to the search, or the chats listed here until it comes.
    var found: [ChatRowState] {
        sidebar.results ?? sidebar.chats.filter { $0.title.localizedStandardContains(search) }
            .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    /// The chats as the sidebar shows them now.
    var chatOrder: [String] { shownChats }

    /// The arrows, and "Previous" and "Next" in the menu: chats and sessions as they are listed.
    func step(_ by: Int) {
        if let next = AgentSidebar.step(sidebarOrder, from: sidebarKey, by: by) { choose(next) }
    }

    /// Edits the title in the sidebar, showing the row first.
    func startRename(_ id: String?) {
        guard let id else { return }
        columns = .all
        if !search.isEmpty, !found.contains(where: { $0.id == id }) { search = "" }
        keyboard.wentElsewhere()
        renamingInFolder = false
        renaming = id
    }

    func showSearch() {
        columns = .all
        keyboard.wentElsewhere()
        focusSearch += 1
    }

    func startEdit(_ message: MessageState) {
        editText = message.text
        editing = message.id
    }

    /// The chosen chat is not read yet: what is written now waits in its box.
    var opening: Bool { selection != nil && (transcript.chat != selection || transcript.phase != .ready) }

    func send() {
        let text = drafts[selection].trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !opening else { return }
        let chat = selection
        drafts[chat] = ""
        toBottom += 1
        if !actions.send(text) { drafts[chat] = text }
    }

    /// A way to start a chat. A whole question is sent at once and leaves what is attached; where it
    /// can't be, and for a beginning, it goes into the empty box.
    func start(_ starter: StarterState) {
        if starter.send && canSendStarter && actions.sendBare(starter.prompt) {
            toBottom += 1
        } else {
            drafts.offer(starter.prompt, for: nil)
            focusComposer += 1
        }
    }

    private var canSendStarter: Bool { connection == .online && !composer.streaming && !composer.modelGone && !composer.noModels }

    func stopAndSend() {
        let text = drafts[selection].trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !opening else { return }
        let chat = selection
        drafts[chat] = ""
        toBottom += 1
        if !actions.stopAndSend(text) { drafts[chat] = text }
    }

    /// While a reply runs, a message can be sent only where it can wait for it.
    var canSend: Bool {
        connection == .online && (!composer.streaming || composer.canQueue) && composer.attachments.allSatisfy { $0.failed == nil && !$0.uploading }
            && (!drafts[selection].allSatisfy(\.isWhitespace) || !composer.attachments.isEmpty)
    }

    /// A request to fix a page goes where the chat takes messages, and not while a reply is written.
    var canSendFix: Bool { connection == .online && !composer.streaming && !composer.modelGone && openHead == nil && transcript.chat != nil }

    /// Sends the request as a message of its own: what is typed and attached stays.
    func sendFix(_ problems: PageProblems) {
        guard canSendFix, !problems.isEmpty else { return }
        toBottom += 1
        if !actions.sendBare(problems.fixRequest) { hint = L("The message could not be sent.") }
    }

    /// The chat takes files, and its model can look at pictures.
    var takesPictures: Bool { composer.model?.images == true && openHead == nil && transcript.chat != nil }

    /// A marked picture goes to the message box, with the words of its notes after what is typed.
    func attachMarked(_ png: Data, name: String, notes: String?) {
        // The server's limit for a picture.
        guard png.count <= 9_000_000 else { return hint = L("The picture is too large to attach.") }
        actions.attachData(png, name)
        if let notes { drafts[selection] = ImageMarks.joined(draft: drafts[selection], notes: notes) }
        focusComposer += 1
    }

    /// Files are attached; folders and links are said to be left out.
    func attach(_ urls: [URL], to session: AgentRef? = nil) {
        let sorted = Attachables.sort(urls) { url in
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
        }
        if !sorted.files.isEmpty {
            if let session = session ?? openHead?.ref {
                // A sub-agent is only read.
                if openHead?.ref != session || openHead?.readOnly != true { actions.attachToSession(sorted.files, session) }
            } else {
                actions.attach(sorted.files)
            }
        }
        if !sorted.folders.isEmpty { hint = L("Folders can't be attached. Choose the files in them.") }
        else if !sorted.links.isEmpty { hint = L("Only files can be attached. Paste a link into your message instead.") }
    }
}

extension BlockState {
    /// An approval or question that waits for the user.
    var openAsk: String? {
        switch self {
        case .approval(let ask) where ask.status == .open || ask.status == .sending: ask.id
        case .question(let ask) where ask.status == .open || ask.status == .sending: ask.id
        default: nil
        }
    }
}

enum SettingsTab: Hashable { case general, computer, chats, appearance, notifications, usage, sharedLinks, about }

/// Whether macOS starts Cerea at login.
enum LoginItemState: Equatable {
    case off, on
    /// Asked for, and the user has to allow it in System Settings.
    case needsApproval
}
