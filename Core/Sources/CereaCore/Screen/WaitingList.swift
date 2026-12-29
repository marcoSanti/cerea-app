#if os(macOS) || os(Linux)
import Foundation
import Observation

/// One approval or question that waits, wherever it was asked.
public struct WaitingItem: Identifiable, Equatable, Sendable {
    public enum Place: Hashable, Sendable {
        case chat(String)
        case session(AgentRef)
    }
    public var id: String
    public var place: Place
    /// The chat's title or the session's.
    public var title: String
    /// Of a session: the computer it runs on.
    public var computer: String?
    public var card: LiveAsk

    public init(id: String, place: Place, title: String, computer: String?, card: LiveAsk) {
        self.id = id; self.place = place; self.title = title; self.computer = computer; self.card = card
    }
}

/// Everything that waits for the user, in all chats and agent sessions, answered from one list.
@MainActor
@Observable
public final class WaitingListModel {
    public private(set) var items: [WaitingItem] = []
    public private(set) var phase = ListPhase.loading
    /// Some computer's sessions could not be asked, so the list may be short.
    public private(set) var incomplete = false
    public var problem: LiveProblem?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let computers: [(id: String, name: String)]
    @ObservationIgnored private var chats: [String: Approval] = [:]
    @ObservationIgnored private var sessions: [String: AgentAsk] = [:]
    @ObservationIgnored private var answering: Set<String> = []
    @ObservationIgnored private var done: Set<String> = []
    @ObservationIgnored private var reads = 0
    /// What was open when the chats ("") and each computer were last read whole.
    @ObservationIgnored private var found: [String: Set<String>] = [:]

    /// `computers`: those that are online, with their names.
    public init(_ context: PageContext, computers: [(id: String, name: String)]) {
        self.context = context
        self.computers = computers
    }

    public func load() async {
        reads += 1
        let read = reads
        if case .failed = phase { phase = .loading }
        let client = context.client
        let answer = await context.attempt { () -> ([Approval], Bool) in
            var all: [Approval] = [], cursor: String?
            for _ in 0..<10 {
                let page = try await client.approvals(cursor: cursor, limit: 100)
                all += page.items
                cursor = page.nextCursor
                if cursor == nil { break }
            }
            return (all, cursor == nil)
        }
        var asks: [AgentAsk] = []
        var whole: [String: [AgentAsk]] = [:]
        var short = false
        for computer in computers {
            let found = await context.attempt { () -> ([AgentAsk], Bool) in
                var out: [AgentAsk] = [], cursor: String?, complete = true
                for _ in 0..<20 {
                    let page = try await client.agentAsks(computer: computer.id, cursor: cursor)
                    out += page.items
                    complete = complete && page.complete != false
                    cursor = page.nextCursor
                    if cursor == nil { break }
                }
                return (out, complete)
            }
            switch found {
            case .success(let (found, complete)):
                asks += found
                if complete { whole[computer.id] = found } else { short = true }
            case .failure: short = true
            case nil: return
            }
        }
        guard read == reads, let answer else { return }
        switch answer {
        case .success(let (found, all)):
            chats = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            sessions = Dictionary(asks.map { (Self.id($0), $0) }, uniquingKeysWith: { a, _ in a })
            incomplete = short
            show(order: found.map(\.id) + asks.map(Self.id))
            phase = .loaded
            // A computer that failed or was not read whole says nothing of what is over.
            var now = whole.mapValues { Set($0.map(Self.id)) }
            now[""] = Set(found.map(\.id))
            let news = now.contains { self.found[$0.key] != $0.value }
            self.found.merge(now) { $1 }
            // Read again until the counts agree: one re-read may fail.
            let differs = context.engine?.account?.waitingDiffers(
                chats: found.map(\.id).filter { !done.contains($0) }, all: all,
                computers: whole.mapValues { $0.filter { !done.contains(Self.id($0)) } }) == true
            if news || differs { recheck(Array(whole.keys)) }
        case .failure(let failure):
            if phase == .loaded { problem = failure } else { phase = .failed(failure) }
        }
    }

    /// The sidebar's count comes from what the account holds, which a lost feed does not update.
    private func recheck(_ computers: [String]) {
        context.engine?.account?.recheckWaiting(computers: computers)
    }

    private static func id(_ ask: AgentAsk) -> String { ask.computerId + "/" + ask.agentId + "/" + ask.id }

    private func show(order: [String]) {
        var builder = TranscriptBuilder()
        builder.answering = answering
        var seen: Set<String> = []
        items = order.compactMap { id in
            guard !done.contains(id), seen.insert(id).inserted else { return nil }
            if let ask = chats[id] {
                var card = builder.live(ask)
                Self.mark(&card, ask)
                return WaitingItem(id: id, place: .chat(ask.conversationId),
                                   title: ask.conversationTitle ?? "", computer: nil, card: card)
            }
            guard let ask = sessions[id] else { return nil }
            var card = builder.live(ask.card)
            card.id = id
            card.status = answering.contains(id) ? .sending : .open
            Self.mark(&card, ask.card)
            AgentsSpace.cover(&card, ask)
            return WaitingItem(id: id, place: .session(AgentRef(computer: ask.computerId, agent: ask.agentId)),
                               title: ask.agentTitle ?? "",
                               computer: computers.first { $0.id == ask.computerId }?.name, card: card)
        }
    }

    /// An action's id says which one it was and what it said, so a changed ask is not answered blind.
    private static func mark(_ card: inout LiveAsk, _ ask: Approval) {
        for i in card.actions.indices where ask.actions.indices.contains(i) {
            card.actions[i].id = AgentsSpace.actionID(ask, i)
        }
    }

    /// What the user chose. Gives back the address to open when the answer was to open one.
    @discardableResult
    public func answer(_ id: String, action: String, values: [String: [String]]) async -> URL? {
        guard !answering.contains(id), let approval = chats[id] ?? sessions[id]?.card else { return nil }
        guard let index = Int(action.prefix { $0 != "#" }), approval.actions.indices.contains(index),
              AgentsSpace.actionID(approval, index) == action,
              let send = TranscriptBuilder.answer(approval, action: index, values: values) else {
            problem = .alreadyAnswered
            await load()
            return nil
        }
        var link: URL?
        if approval.kind.known == .link, send.action == "accept", let url = approval.url.flatMap(URL.init(string:)),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") { link = url }
        let order = items.map(\.id)
        answering.insert(id)
        problem = nil
        show(order: order)
        let client = context.client, session = sessions[id]
        let result: Result<Void, LiveProblem>? = await context.attempt {
            if let session {
                try await client.answerAgentAsk(AgentRef(computer: session.computerId, agent: session.agentId),
                                                ask: session.id, action: send.action, content: send.content)
            } else {
                _ = try await client.answer(approval: id, conversation: approval.conversationId,
                                            action: send.action, content: send.content)
            }
        }
        answering.remove(id)
        switch result {
        case .success: done.insert(id)
        case .failure(let failure):
            if failure == .alreadyAnswered || failure == .gone { done.insert(id) }
            problem = failure
            link = nil
        case nil: return nil
        }
        show(order: order)
        if done.contains(id) { recheck(computers.map(\.id)) }
        return link
    }
}
#endif
