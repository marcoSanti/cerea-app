import CereaCore
import SwiftUI

// The ways into the Schedules page from elsewhere in the window.

extension MacStore {
    /// Whether a chat can be scheduled: the server has scheduled chats.
    @MainActor var canScheduleChats: Bool {
        pages.map { ToolPage.schedules.available($0) && $0.has("schedules") } ?? false
    }

    @MainActor var canScheduleSessions: Bool {
        pages.map { ToolPage.schedules.available($0) && $0.has("agentSchedules") } ?? false
    }

    /// The form for a schedule that posts into this chat.
    @MainActor func scheduleChat(_ chat: ChatRowState) {
        openSchedules { $0.new(ScheduleDraft(chat: chat.id, title: chat.title)) }
    }

    /// The form for a schedule that sends to this session.
    @MainActor func scheduleSession(_ row: AgentRow) {
        var draft = ScheduleDraft(kind: .agent)
        draft.computer = row.id.computer
        draft.workspace = row.folderID
        draft.workspaceName = row.folder
        draft.session = row.folderID.isEmpty ? "" : row.id.agent
        draft.sessionName = row.title
        openSchedules { $0.new(draft) }
    }
}

/// How many schedules need a look, beside the sidebar's way to Tools.
struct SidebarScheduleCount: View {
    let store: MacStore

    var body: some View {
        if let context = store.pages, ToolPage.schedules.available(context) {
            let model = store.schedules(context)
            let count = model.schedules.filter(\.needsAttention).count
            Group {
                if count > 0 {
                    Text(verbatim: String(count)).textFont(10, .semibold).foregroundStyle(Color.danger)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.sunken, in: Capsule())
                        .padding(.trailing, 6)
                        .accessibilityLabel(L("Schedules that need attention: \(count)"))
                        .help(L("Schedules that need attention: \(count)"))
                } else {
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            .allowsHitTesting(false)
            .task(id: context.schedulesRevision) { await model.load() }
        }
    }
}

/// The schedules that post into one chat, among its background work.
struct ChatScheduleRows: View {
    let store: MacStore
    let chat: String
    /// Closes what these rows stand in.
    let leave: () -> Void

    var body: some View {
        if let context = store.pages, store.canScheduleChats {
            let model = store.schedules(context)
            let here = model.schedules.filter { $0.posts(into: chat) }
            VStack(alignment: .leading, spacing: 2) {
                if !here.isEmpty {
                    Text(L("Schedules")).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
                        .padding(.horizontal, 8).accessibilityAddTraits(.isHeader)
                    ForEach(here) { schedule in
                        Button {
                            leave()
                            store.openSchedules { $0.showHistory(schedule.id) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar.badge.clock").foregroundStyle(Color.inkFaint)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: schedule.name).textFont(13).lineLimit(1)
                                    Text(verbatim: schedule.enabled
                                         ? ScheduleWords.repeats(schedule.recurrence) : L("Off"))
                                        .textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                            }
                        }
                        .buttonStyle(RowButtonStyle(selected: false))
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, here.isEmpty ? 0 : 6)
        }
    }
}
