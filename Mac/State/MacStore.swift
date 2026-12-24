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
    var delete: (String) -> Void = { _ in }
    var reload: () -> Void = {}
    var loadMoreChats: () -> Void = {}
    var search: (String) -> Void = { _ in }
    var dismissNotice: () -> Void = {}
    var openFile: (String) -> Void = { _ in }         // file or image id
    var saveFile: (String) -> Void = { _ in }
    var notificationsChanged: () -> Void = {}
    var loadEarlier: () -> Void = {}

    /// False when it was not taken: the draft stays. The attachments are in `composer`.
    var send: (String) -> Bool = { _ in true }
    var stop: () -> Void = {}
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
    var openSystemNotifications: () -> Void = {}
}

/// What is chosen and typed in a question, by field id.
struct AnswerDraft: Equatable {
    var chosen: [String: Set<String>] = [:]
    var typed: [String: String] = [:]
}

/// The state of the window, observed by the views.
@Observable
final class MacStore {
    var phase: Phase = .signedIn {
        didSet { if phase == .signedIn, oldValue != .signedIn { keyboard.screenAppeared() } }
    }
    var connection: Connection = .online
    var account = AccountState(name: "", server: "")
    var sidebar = SidebarState() {
        didSet { if oldValue.chats != sidebar.chats { revealSelection() } }
    }
    var transcript = TranscriptState() {
        didSet { summarize() }
    }
    var composer = ComposerState()
    var starters: [StarterState] = []
    var notifications = NotificationSettings() {
        didSet { if notifications != oldValue { actions.notificationsChanged() } }
    }
    var notice: NoticeState? = nil
    /// A message of the window's own, such as why a dropped folder was not attached.
    var hint: String? = nil
    var shownArtifact: ArtifactState? = nil
    /// A new chat gets its id from the server after it starts: the views keep their state.
    var renamedChats: [String: String] = [:]
    var about = AboutState(version: "0.1.0", project: URL(string: "https://github.com/marcoSanti/cerea-app")!)

    /// nil is a new chat.
    var selection: String? {
        didSet {
            if oldValue != selection {
                editing = nil
                shownArtifact = nil
                hint = nil
                revealedProject = nil
                revealSelection()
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
    /// The user message being edited in place, and its new words. Here, not in the row, which may
    /// be thrown away while scrolled out of sight.
    var editing: String? = nil
    var editText = ""
    var answers: [String: AnswerDraft] = [:]
    var folds = Folds()
    var openProjects: Set<String> = []
    @ObservationIgnored private var revealedProject: String?
    var columns = NavigationSplitViewVisibility.automatic

    /// Kept apart from the transcript, so that the menu bar does not follow every word of a reply.
    private(set) var lastReply: String?
    private(set) var lastReplyHasText = false
    private(set) var hasOpenAsk = false

    // Counters the views watch, so a menu command can reach them.
    var focusComposer = 0 {
        didSet { keyboard.asked() }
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

    @ObservationIgnored var actions = MacActions()
    @ObservationIgnored var persists = false

    var selectedRow: ChatRowState? { sidebar.chats.first { $0.id == selection } }

    private func summarize() {
        let reply = transcript.messages.last { $0.role == .assistant }
        if lastReply != reply?.id { lastReply = reply?.id }
        let text = reply.map { !$0.text.isEmpty } ?? false
        if lastReplyHasText != text { lastReplyHasText = text }
        let asking = transcript.messages.contains { $0.blocks.contains { $0.openAsk != nil } }
        if hasOpenAsk != asking { hasOpenAsk = asking }
    }

    /// Try Again and Edit: not while a reply is written, something waits for an answer, or offline.
    var canRevise: Bool { connection == .online && !composer.streaming && !hasOpenAsk }

    func restore() {
        persists = false
        if let data = AppDefaults.current.data(forKey: "drafts"), let saved = try? JSONDecoder().decode(Drafts.self, from: data) {
            drafts = saved
        }
        let last = AppDefaults.current.string(forKey: "selectedChat")
        persists = true
        // A chat that was still being made when the app quit is not there.
        guard let last, !last.hasPrefix("new-") else { return }
        // With a server, the list isn't there yet: the adapter opens it once it is signed in.
        if sidebar.phase == .loading { selection = last }
        else if sidebar.chats.contains(where: { $0.id == last }) { select(last) }
    }

    func select(_ id: String?) {
        selection = id
        actions.open(id)
    }

    func newChat() {
        select(nil)
        focusComposer += 1
    }

    /// The chat on screen is listed: its project is opened once, and can be closed again.
    private func revealSelection() {
        guard let project = selectedRow?.projectID, project != revealedProject else { return }
        revealedProject = project
        openProjects.insert(project)
    }

    /// The server's answer to the search, or the chats listed here until it comes.
    var found: [ChatRowState] {
        sidebar.results ?? sidebar.chats.filter { $0.title.localizedStandardContains(search) }
            .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    /// The chats as the sidebar shows them now.
    var chatOrder: [String] {
        ChatOrder.shown(projects: sidebar.projects.map(\.id), open: openProjects,
                        chats: sidebar.chats.map { .init(id: $0.id, project: $0.projectID, updated: $0.updated) },
                        found: search.isEmpty ? nil : found.map(\.id))
    }

    func step(_ by: Int) {
        if let next = ChatOrder.step(chatOrder, from: selection, by: by) { select(next) }
    }

    /// Edits the title in the sidebar, showing the row first.
    func startRename(_ id: String?) {
        guard let id else { return }
        columns = .all
        if !search.isEmpty, !found.contains(where: { $0.id == id }) { search = "" }
        if let project = sidebar.chats.first(where: { $0.id == id })?.projectID { openProjects.insert(project) }
        keyboard.wentElsewhere()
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

    func send() {
        let text = drafts[selection].trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        let chat = selection
        drafts[chat] = ""
        toBottom += 1
        if !actions.send(text) { drafts[chat] = text }
    }

    var canSend: Bool {
        connection == .online && !composer.streaming && composer.attachments.allSatisfy { $0.failed == nil && !$0.uploading }
            && (!drafts[selection].allSatisfy(\.isWhitespace) || !composer.attachments.isEmpty)
    }

    /// Files are attached; folders and links are said to be left out.
    func attach(_ urls: [URL]) {
        let sorted = Attachables.sort(urls) { url in
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
        }
        if !sorted.files.isEmpty { actions.attach(sorted.files) }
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

enum SettingsTab: Hashable { case general, appearance, notifications, about }
