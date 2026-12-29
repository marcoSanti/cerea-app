import CereaCore
import SwiftUI

/// Tools, Schedules: the list, one schedule's history, or the form.
struct SchedulesToolView: View {
    let store: MacStore
    let context: PageContext

    var body: some View {
        let model = store.schedules(context)
        Group {
            switch model.route {
            case .list: ScheduleListView(store: store, model: model)
            case .history(let id): ScheduleHistoryView(store: store, model: model, id: id)
            case .editor:
                if let editor = model.editor {
                    ScheduleEditorView(store: store, model: model, editor: editor)
                        .id(ObjectIdentifier(editor))
                }
            }
        }
        // Again when the server says a schedule ran.
        .task(id: context.schedulesRevision) {
            await model.load()
            await model.history?.load()
        }
    }
}

extension MacStore {
    @MainActor func schedules(_ context: PageContext) -> SchedulesModel {
        resourceView.model(context, "schedules") { SchedulesModel($0) }
    }

    /// The Schedules page, at what `go` chooses.
    @MainActor func openSchedules(_ go: (SchedulesModel) -> Void) {
        guard let pages else { return }
        go(schedules(pages))
        page = .tools(.schedules)
    }
}

private struct ScheduleListView: View {
    let store: MacStore
    let model: SchedulesModel
    @State private var deleting: Schedule?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            ProblemLine(problem: model.problem)
            if model.needsSignIn {
                ScheduleSignIn { Task { await model.signInAgain() } }
            } else {
                ListStates(phase: model.phase, empty: model.shown.isEmpty,
                           nothing: L("No schedules yet. Make one here, or choose “Schedule…” in a chat's or a session's menu to start from it."),
                           retry: { Task { await model.load() } }) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(model.shown) { card($0) }
                            footer
                        }
                        .padding(.bottom, 16)
                    }
                }
            }
        }
        .confirmationDialog(L("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { schedule in
            Button(L("Delete"), role: .destructive) { Task { await model.delete(schedule.id) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("The schedule stops and is removed. Sessions it already started stay on the computer, and its past runs stay on record for 90 days."))
        }
    }

    private var head: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            if model.chatsOffered && model.agentsOffered {
                Picker(L("Show schedules for"), selection: $model.filter) {
                    Text(L("All")).tag(SchedulesModel.Filter.all)
                    Text(L("Chats")).tag(SchedulesModel.Filter.chat)
                    Text(L("Agents")).tag(SchedulesModel.Filter.agent)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if model.phase == .loaded, let most = model.maxSchedules {
                let running = String(model.schedules.filter(\.enabled).count), allowed = String(most)
                Text(L("\(running) on · up to \(allowed)")).textFont(11).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 8)
            Button(L("New Schedule")) { model.new() }.buttonStyle(AppButtonStyle(kind: .primary))
        }
    }

    private func card(_ schedule: Schedule) -> some View {
        let offline = schedule.target.agent.map { store.agents.computer($0.computerId)?.status == .offline } ?? false
        let busy = model.busy.contains(schedule.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: schedule.name).textFont(14, .semibold).fixedSize(horizontal: false, vertical: true)
                        ResourceTag(text: schedule.kind == .chat ? L("Chat") : L("Agent"))
                    }
                    if let label = schedule.targetLabel {
                        Text(verbatim: label).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(2)
                    }
                    ScheduleMadeBy(store: store, creator: schedule.createdBy)
                }
                Spacer(minLength: 8)
                Toggle(L("Run \(schedule.name) on its timetable"), isOn: Binding(
                    get: { schedule.enabled }, set: { on in Task { await model.setEnabled(schedule.id, on) } }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(busy)
            }
            facts(schedule)
            if let reason = schedule.disabledReason, !schedule.enabled {
                Label(reason, systemImage: "exclamationmark.triangle").textFont(12).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let issue = schedule.accessIssue, schedule.enabled {
                Label(issue, systemImage: "exclamationmark.triangle").textFont(12).foregroundStyle(Color.warn)
                    .fixedSize(horizontal: false, vertical: true)
            } else if offline && schedule.enabled {
                Text(L("That computer is offline; runs are recorded as missed until it is back."))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            }
            if let run = model.ran, run.scheduleId == schedule.id {
                Text(verbatim: [ScheduleWords.status(run.status), run.detail].compactMap { $0 }.joined(separator: ": "))
                    .textFont(12).foregroundStyle(ScheduleWords.color(run.status))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(L("Run Now")) { Task { await model.runNow(schedule.id) } }
                Button(L("History")) { model.showHistory(schedule.id) }
                Button(L("Edit")) { model.edit(schedule) }
                Button(L("Delete…"), role: .destructive) { deleting = schedule }
                if busy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(AppButtonStyle()).disabled(busy)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }

    private func facts(_ schedule: Schedule) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 3) {
            fact(L("Repeats"), ScheduleWords.repeats(schedule.recurrence) + " · " + schedule.timezone)
            fact(L("Next run"), schedule.enabled
                 ? ScheduleWords.when(schedule.nextRunAt, zone: schedule.timezone) : L("Off"))
            fact(L("Last run"), schedule.lastStatus.map {
                ScheduleWords.status($0) + " · " + ScheduleWords.when(schedule.lastRunAt, zone: schedule.timezone)
            } ?? L("Never"))
            if let again = schedule.again, schedule.enabled {
                let when = ScheduleWords.when(again.at, zone: schedule.timezone)
                fact(L("Checks again"), again.note.map { when + "\n" + $0 } ?? when)
            }
            if let most = schedule.maxOccurrences {
                let ran = String(schedule.firedCount ?? 0), all = String(most)
                fact(L("Runs"), L("\(ran) of \(all)"))
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: label).textFont(11).foregroundStyle(Color.inkFaint)
            Text(verbatim: value).textFont(12).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Scheduled chats run with access the sign-in gave. It is given and stopped on the web.
    @ViewBuilder private var footer: some View {
        if let access = model.access, access.required {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Running while you are away")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
                let used = String(access.chatSchedules ?? 0)
                Text(verbatim: access.granted
                     ? L("Scheduled chats may run while you are away. Chat schedules: \(used).")
                     : L("Scheduled chats can't run while you are away. Sign in again on the web to allow it."))
                    .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                Button(access.granted ? L("Stop on the Web…") : L("Sign In on the Web")) {
                    store.actions.openLink(model.context.client.webPage(access.granted ? "settings/application" : "login"))
                }
                .buttonStyle(.link).textFont(12)
            }
            .padding(.top, 8)
        }
    }
}

private struct ScheduleHistoryView: View {
    let store: MacStore
    let model: SchedulesModel
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ResourceBackButton(title: L("All Schedules")) { model.showList() }
            if let schedule = model.schedule(id) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: schedule.name).textFont(17, .semibold).lineLimit(2)
                        Text(verbatim: [schedule.targetLabel, ScheduleWords.repeats(schedule.recurrence), schedule.timezone]
                            .compactMap { $0 }.joined(separator: " · "))
                            .textFont(12).foregroundStyle(Color.inkMuted).lineLimit(3)
                    }
                    Spacer(minLength: 8)
                    Button(L("Run Now")) { Task { await model.runNow(id) } }.disabled(model.busy.contains(id))
                    Button(L("Edit")) { model.edit(schedule) }
                }
                .buttonStyle(AppButtonStyle())
            }
            ProblemLine(problem: model.problem)
            if model.needsSignIn {
                ScheduleSignIn { Task { await model.signInAgain() } }
            } else if let list = model.history {
                runs(list)
            }
        }
        .task(id: id) { await model.history?.load() }
    }

    private func runs(_ list: ListModel<ScheduleOccurrence>) -> some View {
        ListStates(phase: list.phase, empty: list.items.isEmpty,
                   nothing: L("No runs yet. Every occurrence is listed here, including the ones that did not fire and why."),
                   retry: { Task { await list.load() } }) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(list.items) { row($0) }
                    if list.hasMore {
                        HStack(spacing: 8) {
                            Button(L("Show More")) { Task { await list.more() } }
                                .buttonStyle(AppButtonStyle()).disabled(list.readingMore)
                            if list.readingMore { ProgressView().controlSize(.small) }
                            ProblemLine(problem: list.moreFailed)
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func row(_ run: ScheduleOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ResourceTag(text: ScheduleWords.status(run.status), color: ScheduleWords.color(run.status))
                Text(verbatim: ScheduleWords.when(run.firedAt)).textFont(13)
                if run.trigger == "manual" { Text(L("Run now")).textFont(11).foregroundStyle(Color.inkMuted) }
                if run.trigger == "again" { Text(L("Extra check")).textFont(11).foregroundStyle(Color.inkMuted) }
            }
            if let detail = run.detail {
                Text(verbatim: detail).textFont(12).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let chat = run.result?.chat {
                Button(run.result?.label.map { L("Open chat: \($0)") } ?? L("Open Chat")) {
                    store.select(chat.conversationId)
                }
                .buttonStyle(.link).textFont(12).lineLimit(1)
            } else if let agent = run.result?.agent {
                Button(run.result?.label.map { L("Open session: \($0)") } ?? L("Open Session")) {
                    store.openSession(AgentRef(computer: agent.computerId, agent: agent.agentId))
                }
                .buttonStyle(.link).textFont(12).lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }
}
