import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// What can be done with a chat: in the sidebar, in the toolbar and on the "All Chats" page.
struct ChatMenu: View {
    let store: MacStore
    let chat: ChatRowState
    /// Where the title is edited, when not in the sidebar's list.
    var rename: (() -> Void)? = nil
    /// Asks before deleting, when not the window's own question.
    var delete: (() -> Void)? = nil

    var body: some View {
        Button(L("Rename")) {
            if let rename { rename() } else { store.startRename(chat.id) }
        }
        if store.pages != nil {
            Button(L("Copy Link")) { store.copyLink(.chat(chat.id, artifact: nil)) }
        }
        // A title the user typed stays theirs: the server refuses to replace it.
        if !chat.titleByUser {
            Button(L("Regenerate Title")) { store.actions.regenerateTitle(chat.id) }
        }
        if !chat.archived {
            if !store.sidebar.projects.isEmpty {
                Menu(L("Move to Project")) {
                    ForEach(store.sidebar.projects) { p in
                        Button(p.name) { store.actions.move(chat.id, p.id) }.disabled(p.id == chat.projectID)
                    }
                }
            }
            if chat.projectID != nil {
                Button(L("Remove from Project")) { store.actions.move(chat.id, nil) }
            }
            Button(L("Archive")) { store.archive([chat]) }
            if store.canScheduleChats {
                Button(L("Schedule…")) { store.scheduleChat(chat) }
            }
        } else {
            Button(L("Unarchive")) { store.perform(.unarchive, on: [chat.id]) }
        }
        Divider()
        Button(L("Delete…"), role: .destructive) {
            if let delete { delete() } else { store.confirmingDelete = chat.id }
        }
    }
}

/// The menu of several chats chosen at once: what the web interface does to a selection.
struct PickedChatsMenu: View {
    let store: MacStore
    let chats: [ChatRowState]

    var body: some View {
        if chats.allSatisfy(\.archived) {
            Button(L("Unarchive")) { store.perform(.unarchive, on: chats.map(\.id)) }
        } else {
            Button(L("Archive")) { store.archive(chats.filter { !$0.archived }) }
        }
        Button(L("Delete…"), role: .destructive) { store.deletingChats = chats }
    }
}

// MARK: - Dragging

extension UTType {
    /// Chats dragged inside the app. Its own type, so a text field takes nothing of it.
    static let cereaChats = UTType(exportedAs: "org.cerea.app.chats")
}

struct ChatDrag: Codable, Transferable {
    var ids: [String]
    /// From the date list: dropped back on it, nothing happens.
    var fromList: Bool

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .cereaChats)
    }
}

// MARK: - Questions

/// The questions before chats are deleted or archived out of a project.
struct ChatQuestions: ViewModifier {
    @Bindable var store: MacStore

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { store.confirmingDelete != nil },
                                        set: { if !$0 { store.confirmingDelete = nil } })) {
                if let id = store.confirmingDelete {
                    DeleteChatsSheet(context: store.pages, ids: [id], name: store.row(of: id)?.title ?? "") {
                        store.actions.delete(id, $0)
                    }
                }
            }
            .sheet(isPresented: Binding(get: { store.deletingChats != nil },
                                        set: { if !$0 { store.deletingChats = nil } })) {
                if let chats = store.deletingChats {
                    DeleteChatsSheet(context: store.pages, ids: chats.map(\.id), name: chats.first?.title ?? "") {
                        store.perform(.delete, on: chats.map(\.id), sessions: $0)
                    }
                }
            }
            .confirmationDialog(L("Archive and leave the project?"),
                                isPresented: Binding(get: { store.archivingChats != nil },
                                                     set: { if !$0 { store.archivingChats = nil } }),
                                presenting: store.archivingChats) { chats in
                Button(L("Archive")) { store.perform(.archive, on: chats.map(\.id)) }
            } message: { _ in
                Text(L("An archived chat is taken out of its project."))
            }
    }
}
