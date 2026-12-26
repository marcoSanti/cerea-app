import CereaCore
import SwiftUI

/// The one place in the toolbar for what can be done with the chat on screen.
struct ChatActionsMenu: View {
    @Bindable var store: MacStore
    /// The title being typed for a chat that has no row in the list to edit it in.
    @State private var newTitle = ""
    @State private var renaming: ChatRowState? = nil

    var body: some View {
        Menu {
            if let row = store.selectedRow {
                ChatMenu(store: store, chat: row, rename: listed(row) ? nil : {
                    newTitle = row.title
                    renaming = row
                })
                Divider()
            }
            if store.selection != nil {
                Button(L("Helpers and Background Work…")) { store.present(.list) }
                ChatExportMenu(store: store)
                if store.transcript.instructions != nil {
                    Button(L("View Instructions…")) { store.instructionsShown = true }
                }
            }
        } label: {
            Label(L("Chat actions"), systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .tint(.ink)
        .disabled(store.selection == nil)
        .help(L("Chat actions"))
        .alert(L("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { chat in
            TextField(L("Title"), text: $newTitle)
            Button(L("Rename")) {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, title != chat.title { store.actions.rename(chat.id, title) }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $store.instructionsShown) {
            InstructionsSheet(text: store.transcript.instructions ?? "") { store.instructionsShown = false }
        }
    }

    private func listed(_ row: ChatRowState) -> Bool { store.sidebar.chats.contains { $0.id == row.id } }
}

/// Opens and closes "In This Chat", also while no panel is open. A mark beside it says that something
/// of the chat works or needs the user: from what the app holds, so nothing is asked while it is closed.
struct InThisChatButton: View {
    let store: MacStore

    private var activity: ChatActivity {
        guard let chat = store.selection, store.transcript.chat == chat else { return ChatActivity() }
        let agents = store.agents
        if agents.hidden { return ChatActivity(own: store.transcript.work) }
        let states: [AgentChatSession.State] = store.transcript.sessions.compactMap { agents.chatSessions[$0.ref]?.state }
        return ChatActivity(own: store.transcript.work, sessions: states,
                            mark: agents.chatMarks[chat] ?? AgentRow.Mark.none)
    }

    /// "1 needs you, 2 working"; empty when nothing works or waits.
    private func words(_ activity: ChatActivity) -> String {
        var parts: [String] = []
        if activity.needsYou > 0 {
            let count = activity.needsYou
            parts.append(count == 1 ? L("1 needs you") : L("\(count) need you"))
        }
        if activity.working > 0 {
            let count = activity.working
            parts.append(L("\(count) working"))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        let activity = self.activity
        let said = words(activity)
        let shown = store.panel == .list ? L("Shown") : L("Hidden")
        return Button {
            if store.panel == .list { store.closePage() } else { store.present(.list) }
        } label: {
            if activity.isQuiet {
                Label(L("In This Chat"), systemImage: "tray.full")
            } else {
                // Two shapes, not only two colours: the sidebar's hand and its dot.
                HStack(spacing: 4) {
                    Image(systemName: "tray.full")
                    if activity.needsYou > 0 {
                        Image(systemName: "hand.raised.fill").textFont(10).foregroundStyle(Color.warn)
                    } else {
                        LiveDot()
                    }
                }
            }
        }
        .disabled(store.selection == nil)
        .help(said.isEmpty ? L("In This Chat: what was made here") : L("In This Chat: \(said)"))
        .accessibilityLabel(L("In This Chat"))
        .accessibilityValue(said.isEmpty ? shown : shown + ", " + said)
    }
}

/// The project the chat is in, above it; a click opens the project.
struct ChatProjectBar: View {
    let store: MacStore

    var body: some View {
        if let id = store.selectedRow?.projectID, let name = name(of: id) {
            HStack {
                Button { store.page = .project(id) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder").textFont(11)
                        Text(verbatim: name).textFont(12, .medium).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                }
                .buttonStyle(QuietButtonStyle())
                .foregroundStyle(Color.inkMuted)
                .help(L("Open the project “\(name)”"))
                .accessibilityLabel(L("Project: \(name)"))
                .accessibilityAddTraits(.isLink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.top, 4)
        }
    }

    private func name(of id: String) -> String? {
        store.sidebar.projects.first { $0.id == id }?.name ?? store.transcript.projectName
    }
}

/// At the start of the chat: that it has instructions, and a way to read them.
struct InstructionsPill: View {
    let store: MacStore

    var body: some View {
        Button { store.instructionsShown = true } label: {
            Label(L("Instructions for this chat"), systemImage: "text.alignleft")
                .textFont(11).padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.sunken, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.line))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.inkMuted)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
    }
}

struct InstructionsSheet: View {
    let text: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Instructions")).textFont(15, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("What the assistant was told at the start of this chat."))
                .textFont(12).foregroundStyle(Color.inkMuted)
            ScrollView {
                Text(verbatim: text).textFont(13).lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .card(radius: Radius.md, fill: .sunken)
            HStack {
                CopyButton(text: text, label: L("Copy instructions"), showsTitle: true)
                Spacer()
                Button(L("Done"), action: close).buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .onExitCommand(perform: close)
    }
}
