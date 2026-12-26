import CereaCore
import SwiftUI

/// A plan, a background task or an agent session, as the reply shows it.
struct TaskView: View {
    let task: TaskCardState
    private var shown = Fold("result")
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.agentContext) private var agent
    @Environment(\.textScale) private var scale
    @State private var stopping = false

    init(task: TaskCardState) { self.task = task }

    /// Inside a session: the session this card speaks of, when it is one and is known. A chat's
    /// cards are `AgentSessionCard`.
    private var session: AgentRef? {
        guard let store, !store.agents.hidden, let agent else { return nil }
        let ref = AgentRef(computer: agent.ref.computer, agent: task.id)
        return store.agents.row(ref) == nil ? nil : ref
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                RunIcon(state: task.state, idle: "checkmark.circle").textFont(13).frame(width: 16, height: 17)
                VStack(alignment: .leading, spacing: 2) {
                    Text(InlineMarkdown.codeOnly(task.title, codeSize: (12 * scale).rounded())).textFont(13, .medium).fixedSize(horizontal: false, vertical: true)
                    if let detail = task.detail {
                        Text(InlineMarkdown.codeOnly(detail, codeSize: (10 * scale).rounded())).textFont(11).foregroundStyle(Color.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if task.followUp { Text(L("Carried on a helper that was already running")).textFont(11).foregroundStyle(Color.inkFaint) }
                    if task.automatic { Text(L("Reported automatically when the helper finished")).textFont(11).foregroundStyle(Color.inkFaint) }
                }
                Spacer(minLength: 8)
                if task.kind == .plan, !task.steps.isEmpty {
                    Text(verbatim: "\(task.steps.filter { $0.state == .done }.count)/\(task.steps.count)")
                        .textFont(11).monospacedDigit().foregroundStyle(Color.inkFaint).fixedSize()
                }
                Text(stateWord).textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
            }
            .accessibilityElement(children: .combine)
            if !task.steps.isEmpty { steps.padding(.leading, 26) }
            if let result = task.result, !result.isEmpty {
                Button(shown.isOpen() ? L("Hide Result") : L("Show Result")) { shown.set(!shown.isOpen()) }
                    .buttonStyle(.link).textFont(11).padding(.leading, 26)
                if shown.isOpen() {
                    MonoBox(title: L("Result"), text: result).foldPlace("result").padding(.leading, 26)
                }
            }
            if let session, let store { sessionButtons(session, store).padding(.leading, 26) }
            else if task.kind == .background, agent == nil, let store, let chat = store.selection {
                taskButtons(chat, store).padding(.leading, 26)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }

    private var stateWord: String {
        switch task.state {
        case .running: L("Running")
        case .waiting: L("Waiting for you")
        case .done: L("Done")
        case .failed: L("Failed")
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(task.steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: step.state == .done ? "checkmark.circle.fill" : step.state == .running ? "circle.dotted"
                          : step.state == .skipped ? "minus.circle" : "circle")
                        .textFont(11)
                        .foregroundStyle(step.state == .done ? Color.ok : step.state == .running ? Color.brand : Color.inkFaint)
                        .accessibilityLabel(step.state == .done ? L("Done") : step.state == .running ? L("In progress")
                                            : step.state == .skipped ? L("Skipped") : L("Not done"))
                    Text(InlineMarkdown.codeOnly(step.label, codeSize: (11 * scale).rounded())).textFont(12).strikethrough(step.state == .skipped)
                        .foregroundStyle(step.state == .running ? Color.ink : Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func taskButtons(_ chat: String, _ store: MacStore) -> some View {
        Flow(spacing: 8) {
            Button(L("Open Transcript")) { store.shownWork = ShownWork(chat: chat, subject: .task(task.id)) }
                .buttonStyle(AppButtonStyle())
            if task.state == .running {
                Button(L("Stop")) { stop(chat) }.buttonStyle(AppButtonStyle(kind: .deny)).disabled(stopping)
            }
        }
    }

    private func stop(_ chat: String) {
        guard let context = store?.pages else { return }
        stopping = true
        Task { @MainActor in
            let client = context.client, id = task.id
            let answer = await context.attempt { try await client.cancel(task: id, conversation: chat) }
            stopping = false
            if case .failure(let problem)? = answer { context.show(.stop, problem) }
        }
    }

    @ViewBuilder private func sessionButtons(_ session: AgentRef, _ store: MacStore) -> some View {
        if let agent {
            Button(L("Open Session")) { store.agentsActions?.open(session, in: agent.place) }
                .buttonStyle(AppButtonStyle())
        }
    }
}
