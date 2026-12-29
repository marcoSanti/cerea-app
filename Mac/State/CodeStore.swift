import CereaCore
import SwiftUI

/// What the screens about code keep while they are shown: the open sheet and, per folder, the
/// models of the panel's tabs.
@Observable
final class CodeUI {
    var sheet: CodeSheet?
    /// The tab beside a session when it is not the changes.
    var tab: CodePanelTab?
    /// The tab each folder's screen was left on.
    var folderTabs: [String: FolderTab] = [:]
    /// The sheet's model, kept while it is open.
    @ObservationIgnored private var models: [String: AnyObject] = [:]
    @ObservationIgnored private weak var context: PageContext?

    /// One for each thing shown, made when first asked for and dropped with the account.
    @MainActor
    func model<Model: AnyObject>(_ context: PageContext, _ key: String, make: (PageContext) -> Model) -> Model {
        if self.context !== context {
            models = models.filter { Self.typedIn($0.value) }
            self.context = context
        }
        if let kept = models[key] as? Model { return kept }
        let made = make(context)
        models[key] = made
        return made
    }

    /// Nothing of one account stays for the next. Files with typed words stay through a sign-in
    /// that ended: the same account goes on with them, and another one has them thrown away first
    /// (`discardFiles`).
    @MainActor func reset() {
        sheet = nil
        tab = nil
        folderTabs = [:]
        models = models.filter { Self.typedIn($0.value) }
        context = nil
    }

    @MainActor private static func typedIn(_ model: AnyObject) -> Bool {
        (model as? CodeFilesModel)?.unsaved == true || (model as? ShownFileModel)?.dirty == true
    }

    /// Files a session showed that are being edited.
    @MainActor private var shownModels: [ShownFileModel] { models.values.compactMap { $0 as? ShownFileModel } }

    @MainActor private var fileModels: [CodeFilesModel] { models.values.compactMap { $0 as? CodeFilesModel } }

    @MainActor var hasUnsavedFiles: Bool { fileModels.contains { $0.unsaved } || shownModels.contains { $0.dirty } }

    /// False when a file could not be saved.
    @MainActor func saveFiles() async -> Bool {
        var all = true
        for model in fileModels {
            if !(await model.saveAll()) { all = false }
        }
        for model in shownModels where model.dirty {
            if !(await model.saveDraft()) { all = false }
        }
        return all
    }

    @MainActor func discardFiles() {
        for model in fileModels { model.discardAll() }
        for model in shownModels { model.discard() }
        // Nothing is left to keep a model of a sign-in that is over.
        models = models.filter { ($0.value as? CodeFilesModel)?.orphaned != true }
    }

    @MainActor func rebindFiles(_ context: PageContext) {
        for model in fileModels { model.rebind(context) }
        for model in shownModels { model.rebind(context) }
    }

    func forget(_ prefix: String) {
        models = models.filter { !$0.key.hasPrefix(prefix) }
    }
}

enum CodeSheet: Identifiable, Equatable {
    case permissions(AgentRef)
    case connectors(AgentRef)
    /// `upto` is the message the copy stops at; nil: the whole conversation.
    case fork(AgentRef, upto: String?)
    /// `text` is the message that will be taken back.
    case undo(AgentRef, message: String, text: String)
    case tryAgain(AgentRef, message: String, text: String, files: Bool)
    case addFolder(computer: String)
    case worktree(computer: String, folder: String)
    case renameFolder(computer: String, folder: String)
    case removeFolder(computer: String, folder: String)
    case removeComputer(String)
    case upgrade(computer: String)
    case profiles(computer: String)
    case cloud

    var id: String {
        switch self {
        case .permissions(let ref): "permissions/" + ref.draftKey
        case .connectors(let ref): "connectors/" + ref.draftKey
        case .fork(let ref, let upto): "fork/" + ref.draftKey + "/" + (upto ?? "")
        case .undo(let ref, let message, _): "undo/" + ref.draftKey + "/" + message
        case .tryAgain(let ref, let message, _, _): "again/" + ref.draftKey + "/" + message
        case .addFolder(let computer): "add/" + computer
        case .worktree(let computer, let folder): "worktree/" + computer + "/" + folder
        case .renameFolder(let computer, let folder): "rename/" + computer + "/" + folder
        case .removeFolder(let computer, let folder): "remove/" + computer + "/" + folder
        case .removeComputer(let computer): "forget/" + computer
        case .upgrade(let computer): "upgrade/" + computer
        case .profiles(let computer): "profiles/" + computer
        case .cloud: "cloud"
        }
    }
}

extension LiveMapping {
    static func words(_ problem: CodeProblem) -> String {
        switch problem {
        case .offline: L("The server didn't answer. Check your connection.")
        case .computerOffline: L("The computer is offline.")
        case .unsure: L("The computer didn't answer. It may have happened: look before trying again.")
        case .notSupported: L("This computer can't do that. galopin there may need an update.")
        case .signIn: L("Sign in again to use your computers.")
        case .notFound: L("It isn't there any more.")
        case .fileChanged: L("The file changed on the computer since you opened it.")
        case .worktreeHasChanges: L("The worktree has changes that are not committed.")
        case .commitFailed(_, let timedOut):
            timedOut ? L("The commit's hooks ran out of time.") : L("The commit was refused by a hook.")
        case .server(let text): text
        case .other: L("Something went wrong.")
        }
    }
}

extension MacStore {
    /// "/new", "/compact" and "/undo" are Cerea's own; true when the draft was one of them.
    func sessionCommand(_ text: String, _ session: SessionState) -> Bool {
        switch text {
        case "/new":
            startSession(computer: session.ref.computer, folder: session.workspaceID)
        case "/compact" where session.abilities.compact:
            agentsDo { $0.compact(session.ref) }
        case "/undo" where session.abilities.undo:
            // Never sent to the agent as words.
            guard let last = session.lastSent else {
                hint = L("There is nothing to undo.")
                return true
            }
            code.sheet = .undo(session.ref, message: last.id, text: last.text)
        default:
            return false
        }
        return true
    }

    func stopAndSendToSession(in place: AgentPlace) {
        guard let session = session(in: place), canSend(session) else { return }
        let key = session.draftKey
        let text = drafts[key].trimmingCharacters(in: .whitespacesAndNewlines)
        // A command doesn't go mid turn.
        guard !text.hasPrefix("/") else { return }
        drafts[key] = ""
        var taken = false
        agentsDo { taken = $0.stopAndSend(text, to: session.ref) }
        if !taken { drafts[key] = text }
    }

    /// Adds a quote to the message box of the session on screen and gives it the keyboard.
    func ask(about quote: String, in ref: AgentRef) {
        let key = ref.draftKey
        let before = drafts[key]
        drafts[key] = before.isEmpty || before.hasSuffix("\n") ? before + quote : before + "\n\n" + quote
        focusComposer += 1
    }
}

extension SessionState {
    /// The newest message of the user's that the session has, to take back.
    var lastSent: (id: String, text: String)? {
        for message in transcript.messages.reversed() where message.role == .user {
            if message.blocks.contains(where: { if case .failure = $0 { true } else { false } }) { continue }
            let text = message.blocks.compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
            return (message.id, text)
        }
        return nil
    }
}
