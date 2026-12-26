// The sessions a chat started, for the cards in that chat: how each stands and what it asks,
// without following it.
#if os(macOS) || os(Linux)
import Foundation

extension AgentsSpace {
    func watch(_ refs: Set<AgentRef>) {
        guard !closed, refs != watched else { return }
        watched = refs
        looked.formIntersection(refs)
        cardAnswered = cardAnswered.filter { refs.contains($0.key) }
        for computer in Set(refs.map(\.computer)) {
            refreshTree(computer)
            refreshAsks(computer)
        }
        changed()
    }

    func chatSessions() -> [AgentRef: AgentChatSession] {
        // Without agents for this user a card is only the record.
        guard phase != .hidden else { return [:] }
        return Dictionary(uniqueKeysWithValues: watched.map { ($0, chatSession($0)) })
    }

    private func chatSession(_ ref: AgentRef) -> AgentChatSession {
        guard let machine = machines.first(where: { $0.id == ref.computer }) else {
            return AgentChatSession(state: phase == .ready ? .missing : .checking)
        }
        let asks = cardAsks(ref)
        // One answered from the card stays on it.
        let open = asks.contains { if case .answered = $0.status { false } else { true } }
        guard Self.status(machine) == .online else {
            let done = !open && trees[ref.computer]?.agents[ref.agent].map(Self.atRest) == true
            return AgentChatSession(state: .offline, finished: done)
        }
        guard let record = trees[ref.computer]?.agents[ref.agent] else {
            return AgentChatSession(state: open ? .needsYou : looked.contains(ref) ? .missing : .checking, asks: asks)
        }
        let state: AgentChatSession.State = if open || record.treeState?.known == .waiting_approval {
            .needsYou
        } else {
            switch record.treeState?.known {
            case .running: .working
            case .error: .failed
            default: .idle
            }
        }
        return AgentChatSession(state: state, asks: asks, finished: state == .idle && Self.atRest(record))
    }

    /// Idle for certain: a state this app does not know is not.
    private static func atRest(_ record: AgentRecord) -> Bool {
        record.state.known == .idle && (record.treeState == nil || record.treeState?.known == .idle)
            && (record.subagents?.running ?? 0) == 0 && (record.subagents?.waiting ?? 0) == 0
    }

    private func cardAsks(_ ref: AgentRef) -> [LiveAsk] {
        let answered = (views[ref]?.answered ?? []) + (cardAnswered[ref] ?? [])
        let done = Set(answered.map(\.0.id))
        var builder = TranscriptBuilder()
        builder.answering = cardAnswering.union(views[ref]?.answering ?? [])
        // What was answered from a card stays on it; the session's own answers are its transcript's.
        var out = (cardAnswered[ref] ?? []).map { pair -> LiveAsk in
            var card = builder.live(pair.0)
            card.status = .answered(pair.1)
            return card
        }
        for ask in asks[ref.computer] ?? [] where ask.rootAgentId == ref.agent && !done.contains(Self.askID(ask)) {
            var card = ask.card
            card.id = Self.askID(ask)
            if ask.agentId != ref.agent { card.askedBy = ask.agentTitle ?? card.askedBy }
            var live = builder.live(card)
            Self.finish(&live, ask)
            out.append(live)
        }
        return out
    }
}
#endif
