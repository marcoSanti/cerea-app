import CereaCore
import SwiftUI

/// What the reviewer decided about the user's own computers.
struct ReviewLogView: View {
    let store: MacStore
    let page: AgentSettingsPageModel

    var body: some View {
        @Bindable var page = page
        VStack(alignment: .leading, spacing: 8) {
            ResourceBackButton(title: L("Agents")) { store.resourceView.showsReviewLog = false }
            Text(L("Review Log")).textFont(17, .semibold)
            Text(L("What the reviewer decided for your requests, newest first, kept 90 days. Commands and paths are shortened."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Picker(L("Computer"), selection: $page.logComputer) {
                    Text(L("All computers")).tag("")
                    ForEach(page.logComputers.sorted { $0.value < $1.value }, id: \.key) { Text(verbatim: $0.value).tag($0.key) }
                }
                Picker(L("Outcome"), selection: $page.logOutcome) {
                    Text(L("All outcomes")).tag("")
                    ForEach(ReviewLogEntry.outcomes, id: \.self) { Text(verbatim: words($0)).tag($0) }
                }
                Picker(L("Kind of action"), selection: $page.logKind) {
                    Text(L("All kinds")).tag("")
                    ForEach(AgentPermissionKinds.all, id: \.self) { Text(verbatim: AgentKindName.of($0)).tag($0) }
                }
            }
            .labelsHidden()
            if page.needsSignIn { AgentSignInNotice(page: page) }
            content
        }
        .task(id: [page.logComputer, page.logOutcome, page.logKind]) { await page.readLog() }
    }

    @ViewBuilder private var content: some View {
        ListStates(phase: page.logPhase, empty: page.log.isEmpty, nothing: L("Nothing reviewed yet."),
                   retry: { Task { await page.readLog() } }) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(page.log) { row($0) }
                    if page.logCursor != nil {
                        ResourceProblemLine(problem: page.logMoreProblem)
                        Button(L("Older Entries")) { Task { await page.readLog(more: true) } }.padding(.top, 6)
                            .disabled(page.logReadingMore)
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func words(_ outcome: String) -> String {
        switch outcome {
        case "allowed": L("Allowed")
        case "escalated": L("Sent to you")
        case "error": L("Error")
        case "read-only": L("Allowed: read-only")
        default: outcome
        }
    }

    private func row(_ entry: ReviewLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ResourceTag(text: words(entry.outcome),
                            color: entry.outcome == "error" ? .danger : entry.outcome == "escalated" ? .warn : .inkMuted)
                ResourceTag(text: AgentKindName.of(entry.class))
                Text(verbatim: facts(entry)).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
            }
            Text(verbatim: entry.summary).textFont(12, design: .monospaced).textSelection(.enabled).lineLimit(3)
            if let reason = entry.reason, !reason.isEmpty {
                Text(verbatim: reason).textFont(11).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    private func facts(_ entry: ReviewLogEntry) -> String {
        let form = ISO8601DateFormatter()
        form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = form.date(from: entry.time) ?? ISO8601DateFormatter().date(from: entry.time)
        var parts = [date?.formatted(date: .abbreviated, time: .shortened) ?? entry.time,
                     entry.computerName ?? entry.computerId]
        if let p = entry.probability { parts.append(p.formatted(.percent.precision(.fractionLength(0)))) }
        if entry.applied == false { parts.append(L("not applied")) }
        return parts.joined(separator: " · ")
    }
}
