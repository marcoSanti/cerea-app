import CereaCore
import SwiftUI

/// The question before anything that deletes chats: what goes, the agent sessions the chats started,
/// and one tick that keeps all of them. As the web's delete dialogs.
struct DeleteSheet<Detail: View>: View {
    enum Kind { case chat, chats, project, projects, all }

    private let kind: Kind
    private let title: String
    private let confirm: String
    /// The chats stay: their sessions are neither shown nor waited for.
    private let keepsChats: Bool
    private let returnDeletes: Bool
    private let detail: Detail
    private let delete: (SessionsDecision) -> Void
    @State private var question: StartedSessionsQuestion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.textScale) private var scale

    @MainActor
    init(context: PageContext?, scope: StartedScope, kind: Kind, title: String, confirm: String = L("Delete"),
         keepsChats: Bool = false, returnDeletes: Bool = true, @ViewBuilder detail: () -> Detail,
         delete: @escaping (SessionsDecision) -> Void) {
        self.kind = kind
        self.title = title
        self.confirm = confirm
        self.keepsChats = keepsChats
        self.returnDeletes = returnDeletes
        self.detail = detail()
        self.delete = delete
        _question = State(initialValue: StartedSessionsQuestion(context, scope))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).textFont(15, .semibold).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            detail
            if !keepsChats { sessions }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(confirm, role: .destructive) {
                    let decision = keepsChats ? .nothing : question.decision
                    dismiss()
                    delete(decision)
                }
                .buttonStyle(AppButtonStyle(kind: .deny))
                .keyboardShortcut(returnDeletes ? KeyboardShortcut.defaultAction : nil)
                .disabled(!keepsChats && question.checking)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: (440 * min(scale, 1.3)).rounded())
        .background(Color.page)
        .task { await question.check() }
    }

    @ViewBuilder private var sessions: some View {
        let items = question.items
        let failed = question.phase == .failed
        if question.checking {
            if question.slow {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("Checking for agent sessions…")).textFont(12).foregroundStyle(Color.inkMuted)
                }
            }
        } else if failed || !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: failed ? unchecked : intro(items.count)).textFont(12)
                    .foregroundStyle(failed ? Color.inkMuted : Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !failed { list(items) }
                Toggle(!failed && items.count == 1 ? L("Keep this session") : L("Keep these sessions"),
                       isOn: $question.keep)
                    .textFont(13)
                if !question.keep {
                    Text(L("Deleted sessions are gone for good, with their transcripts and any attached files. Files on the computer stay."))
                        .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func list(_ items: [StartedAgent]) -> some View {
        let rows = VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                let name = item.title.flatMap { $0.isEmpty ? nil : $0 } ?? L("Untitled session")
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: PlainText.visible(name)).textFont(12).lineLimit(1).help(name)
                    Text(verbatim: PlainText.visible(notes(item))).textFont(11).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A scroll view takes all the height it is offered, so only a long list is put in one.
        Group {
            if items.count > 4 { ScrollView { rows }.frame(height: (200 * scale).rounded()) }
            else { rows }
        }
        .card(radius: Radius.md)
    }

    /// Where it is, what it does, and what is special about it.
    private func notes(_ item: StartedAgent) -> String {
        let computer = item.computer ?? ""
        var out = [item.workspace.flatMap { $0.isEmpty ? nil : computer + " › " + $0 } ?? computer]
        switch item.state?.known {
        case .waiting_approval: out.append(L("Needs you"))
        case .running: out.append(L("Working"))
        default: break
        }
        if item.computerOffline == true, !question.keep {
            out.append(L("Computer is offline: deleted when it is back, with any sessions it started"))
        }
        if item.usedByAnotherConversation == true { out.append(L("Another chat also uses it")) }
        return out.joined(separator: " · ")
    }

    private func intro(_ count: Int) -> String {
        let n = String(count), one = count == 1
        return switch kind {
        case .chat:
            one ? L("This chat started 1 agent session. It is deleted with the chat.")
                : L("This chat started \(n) agent sessions. They are deleted with the chat.")
        case .chats:
            one ? L("These chats started 1 agent session. It is deleted with them.")
                : L("These chats started \(n) agent sessions. They are deleted with them.")
        case .project:
            one ? L("This project's chats started 1 agent session. It is deleted with them.")
                : L("This project's chats started \(n) agent sessions. They are deleted with them.")
        case .projects:
            one ? L("These projects' chats started 1 agent session. It is deleted with them.")
                : L("These projects' chats started \(n) agent sessions. They are deleted with them.")
        case .all:
            one ? L("Your chats started 1 agent session. It is deleted with them.")
                : L("Your chats started \(n) agent sessions. They are deleted with them.")
        }
    }

    private var unchecked: String {
        switch kind {
        case .chat: L("Could not check whether this chat started agent sessions. Any it started are kept unless you untick the box.")
        case .chats: L("Could not check whether these chats started agent sessions. Any they started are kept unless you untick the box.")
        case .project: L("Could not check whether this project's chats started agent sessions. Any they started are kept unless you untick the box.")
        case .projects: L("Could not check whether these projects' chats started agent sessions. Any they started are kept unless you untick the box.")
        case .all: L("Could not check whether your chats started agent sessions. Any they started are kept unless you untick the box.")
        }
    }
}

/// Before one chat or several are deleted.
struct DeleteChatsSheet: View {
    let context: PageContext?
    let ids: [String]
    /// Of the only one.
    let name: String
    let delete: (SessionsDecision) -> Void

    var body: some View {
        DeleteSheet(context: context, scope: .chats(ids), kind: ids.count == 1 ? .chat : .chats,
                    title: ids.count == 1 ? L("Delete this chat?") : L("Delete \(String(ids.count)) chats?")) {
            Text(verbatim: ids.count == 1 ? L("“\(name)” will be deleted on all your devices.")
                     : L("They will be deleted on all your devices."))
                .textFont(13).fixedSize(horizontal: false, vertical: true)
        } delete: { delete($0) }
        // Asked about other chats, it is another question: the list shown is always theirs.
        .id(ids)
    }
}
