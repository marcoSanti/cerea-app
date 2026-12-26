import CereaCore
import SwiftUI

/// A coding-agent session the chat started or wrote to: how it stands, what it asks, and the ways
/// into it. Without coding agents it is only the record.
struct AgentSessionCard: View {
    let task: TaskCardState
    let messageID: String
    @Bindable var store: MacStore

    private var session: LiveTaskSession? { task.session }
    private var ref: AgentRef {
        AgentRef(computer: session?.computer ?? "", agent: session?.agent ?? "")
    }
    private var found: ChatSessionState? { store.agents.hidden ? nil : store.agents.chatSessions[ref] }
    /// Deleted by the chat, said by this card or a later one.
    private var deleted: Bool { session?.action == "deleted" || store.sessionCards.deleted.contains(ref) }
    private var gone: Bool { deleted || found?.state == .missing }
    /// Only the last card of a session carries what it asks.
    private var latest: Bool { store.sessionCards.latest[ref] == messageID }
    private var following: Bool { store.besideHead?.ref == ref && store.panel == nil }
    private var asks: [BlockState] { latest && !gone ? found?.asks ?? [] : [] }
    private var device: String { store.agents.computer(ref.computer)?.name ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").textFont(12)
                    .foregroundStyle(Color.inkFaint).frame(width: 16, height: 17).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: task.title).textFont(13, .semibold).lineLimit(2).help(task.title)
                    Text(verbatim: route).textFont(11).foregroundStyle(Color.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if deleted {
                    Label(L("Deleted"), systemImage: "trash").textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
                } else if let found {
                    AgentSessionStatePill(state: found.state)
                }
            }
            .accessibilityElement(children: .combine)
            if !gone { note }
            if let wake = session?.wake { wakeNote(wake) }
            if following && !asks.isEmpty {
                Text(L("Waiting for your answer in the side panel.")).textFont(12).foregroundStyle(Color.inkMuted)
                    .padding(.leading, 26)
            } else {
                ForEach(BlockState.keyed(asks), id: \.key) { ask($0.block) }
            }
            if found != nil, !gone, found?.state != .signInAgain { buttons }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 620, alignment: .leading)
        .card(radius: Radius.md)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Session: \(task.title)"))
    }

    /// What the reply did, and where.
    private var route: String {
        let place = task.detail ?? device
        return switch session?.action {
        case "started": L("Started · \(place)")
        case "ended": L("Ended · \(place)")
        case "deleted": L("Deleted · \(place)")
        default: L("Prompted · \(place)")
        }
    }

    @ViewBuilder private var note: some View {
        if found?.state == .offline {
            Text(L("\(device) is offline. The session is there when it is back.")).textFont(11)
                .foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true).padding(.leading, 26)
        } else if found?.state == .signInAgain {
            HStack(spacing: 8) {
                Text(L("Sign in again to see how it stands.")).textFont(11).foregroundStyle(Color.inkMuted)
                Button(L("Sign In Again")) { store.actions.signInAgain() }.buttonStyle(.link).textFont(11)
            }
            .padding(.leading, 26)
        }
    }

    @ViewBuilder private func wakeNote(_ wake: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(wake == "needs-access"
                 ? L("To let this chat carry on by itself when an agent finishes, give it your background sign-in. Until then it only tells you.")
                 : L("This chat already carried on by itself too often in the last hour, so this time it only tells you."))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if wake == "needs-access" {
                Button(L("Sign In on the Web to Allow It")) { store.actions.openAgentsOnTheWeb() }
                    .buttonStyle(.link).textFont(11)
            }
        }
        .padding(.leading, 26)
    }

    /// An approval or a question of the session, answered here.
    @ViewBuilder private func ask(_ block: BlockState) -> some View {
        switch block {
        case .approval(let approval): ApprovalCard(approval: approval, actions: actions)
        case .question(let question):
            QuestionCard(question: question, actions: actions,
                         draft: Binding(get: { store.answers[question.id] ?? AnswerDraft() },
                                        set: { store.answers[question.id] = $0 }))
        default: EmptyView()
        }
    }

    private var actions: MacActions {
        var actions = store.actions
        let store = store, ref = ref
        actions.answer = { store.agentsActions?.answer($0, action: $1, values: $2, of: ref) }
        return actions
    }

    private var buttons: some View {
        Flow(spacing: 8) {
            if following {
                Button(L("Close Panel")) { store.closeBeside() }.buttonStyle(AppButtonStyle())
            } else {
                Button(L("Follow Here")) { store.follow(ref) }.buttonStyle(AppButtonStyle())
            }
            Button(L("Open Session")) { store.openSession(ref) }.buttonStyle(AppButtonStyle())
        }
        .padding(.leading, 26)
    }
}

/// How a session stands, on its card and in "In This Chat".
struct AgentSessionStatePill: View {
    let state: AgentChatSession.State

    var body: some View {
        switch state {
        case .checking: pill(L("Checking…"), "ellipsis", Color.inkFaint)
        case .offline: pill(L("Offline"), "wifi.slash", Color.inkFaint)
        case .missing: pill(L("No longer on this computer"), "questionmark.folder", Color.inkFaint)
        case .needsYou: pill(L("Needs you"), "questionmark.circle", Color.warn)
        case .working:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("Working")).textFont(11).foregroundStyle(Color.inkMuted)
            }
            .fixedSize()
        case .failed: pill(L("Failed"), "exclamationmark.triangle", Color.danger)
        case .idle: pill(L("Idle"), "checkmark.circle", Color.ok)
        case .signInAgain: EmptyView()
        }
    }

    private func pill(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).textFont(11).foregroundStyle(color).fixedSize()
    }
}
