import CereaCore
import SwiftUI

/// The words of timetables and runs, as the web interface has them.
enum ScheduleWords {
    static func repeats(_ r: ScheduleRecurrence) -> String {
        switch r.type.known {
        case .hours:
            let every = String(r.hours?.every ?? 1)
            return r.hours?.every == 1 ? L("Every hour") : L("Every \(every) hours")
        case .daily:
            let at = r.daily?.at ?? ""
            return L("Every day at \(at)")
        case .weekdays:
            let at = r.weekdays?.at ?? ""
            return L("Weekdays at \(at)")
        case .weekly:
            let day = weekday(r.weekly?.day ?? 0), at = r.weekly?.at ?? ""
            return L("Every \(day) at \(at)")
        case .cron:
            let expression = r.cron?.expr ?? ""
            return L("Cron \(expression)")
        case nil: return r.type.raw
        }
    }

    /// Sunday is 0, as the server counts.
    static func weekday(_ day: Int) -> String {
        let names = Calendar.current.standaloneWeekdaySymbols
        return names.indices.contains(day) ? names[day] : ""
    }

    static func status(_ status: Open<ScheduleRunStatus>) -> String {
        switch status.known {
        case .sent: L("Sent")
        case .failed: L("Failed")
        case .skippedStillRunning: L("Skipped: still running")
        case .skippedNoAccess: L("Skipped: sign in again")
        case .missedOffline: L("Missed: computer offline")
        case .missedDowntime: L("Missed: Cerea was down")
        case nil: status.raw
        }
    }

    static func color(_ status: Open<ScheduleRunStatus>) -> Color {
        switch status.known {
        case .failed: .danger
        case .skippedNoAccess: .warn
        default: .inkMuted
        }
    }

    /// A time in the schedule's own zone, which may not be the Mac's.
    static func when(_ text: String?, zone: String? = nil) -> String {
        guard let text, let date = parseDate(text) else { return "—" }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
        if let zone, let timeZone = TimeZone(identifier: zone) { style.timeZone = timeZone }
        return date.formatted(style)
    }

    static func problem(_ problem: ScheduleDraft.Problem) -> String {
        switch problem {
        case .name: L("Give the schedule a name.")
        case .grant: L("Background access is missing: sign in again first, so the schedule can run while you are away.")
        case .chat: L("Choose the chat to continue.")
        case .model: L("Choose a model for the new chats.")
        case .computer: L("Choose the computer it runs on.")
        case .workspace: L("Choose a workspace.")
        case .folder: L("Enter the new workspace's directory.")
        case .prompt: L("Write the prompt it sends.")
        case .stopAfter: L("Stop after must be a whole number of runs from 1 to 100000, or empty.")
        }
    }
}

/// Shown instead of what needs a sign-in of the last days.
struct ScheduleSignIn: View {
    let signIn: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(L("Schedules need a sign-in from the last 7 days.")).textFont(13).foregroundStyle(Color.inkMuted)
                .multilineTextAlignment(.center)
            Button(L("Sign In Again"), action: signIn).buttonStyle(AppButtonStyle(kind: .primary))
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
        .padding(32)
    }
}

/// Who made it, when the assistant or an agent did, with the way there.
struct ScheduleMadeBy: View {
    let store: MacStore
    let creator: ScheduleCreator?

    var body: some View {
        if let chat = creator?.chat {
            line(L("Created by the assistant in"), chat.title ?? L("a chat")) { store.select(chat.conversationId) }
        } else if let agent = creator?.agent {
            line(L("Created by an agent in"), agent.title ?? L("a session")) {
                store.openSession(AgentRef(computer: agent.computerId, agent: agent.agentId))
            }
        }
    }

    private func line(_ words: String, _ name: String, _ open: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles").accessibilityHidden(true)
            Text(verbatim: words)
            Button(name.isEmpty ? L("a chat") : name, action: open).buttonStyle(.link).lineLimit(1)
        }
        .textFont(11).foregroundStyle(Color.inkMuted)
    }
}
