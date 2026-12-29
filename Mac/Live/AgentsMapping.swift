import CereaCore
import Foundation

/// `AgentsState` to the screens' values, and the words for its codes.
extension LiveMapping {
    /// The lists, and the sessions on screen; the Changes are shown as they are.
    mutating func agents(_ state: AgentsState) -> (lists: AgentsViewState, open: SessionState?, beside: SessionState?) {
        var out = AgentsViewState()
        out.phase = state.phase
        out.computers = state.computers
        out.others = state.others
        out.sessions = state.sessions.map { row in
            var row = row
            if row.title.isEmpty { row.title = L("New Session") }
            return row
        }
        out.subagents = state.subagents.map { sub in
            var sub = sub
            if sub.title.isEmpty { sub.title = L("Sub-agent") }
            return sub
        }
        out.chatMarks = state.chatMarks
        out.chatSessions = state.chatSessions.mapValues { found in
            ChatSessionState(state: found.state, asks: found.asks.map { ask($0) }, finished: found.finished)
        }
        let open = state.open.map { session($0) }, beside = state.beside.map { session($0) }
        out.start = state.start
        out.startProblem = state.start?.problem.map(Self.words)
        out.notice = state.notice.map { NoticeState(id: $0.id, text: Self.words($0)) }
        return (out, open, beside)
    }

    private mutating func session(_ session: AgentSession) -> SessionState {
        var out = SessionState(ref: session.ref)
        out.title = session.title.isEmpty ? L("New Session") : session.title
        out.computer = session.computer
        out.folder = session.folder
        var transcript = TranscriptState()
        transcript.phase = switch session.phase {
        case .loading: .loading
        case .failed: .failed
        case .ready: .ready
        }
        transcript.hasEarlier = session.hasEarlier
        transcript.loadingEarlier = session.loadingEarlier
        transcript.earlierFailed = session.earlierFailed
        transcript.messages = session.messages.map { message in
            var shown = self.message(message)
            // A session is a list: only a message that did not get through is tried again.
            if message.blocks.contains(where: { if case .notSent = $0 { true } else { false } }) { return shown }
            shown.blocks = shown.blocks.map { block in
                if case .failure(var failure) = block { failure.canRetry = false; return .failure(failure) }
                return block
            }
            return shown
        }
        out.transcript = transcript
        out.link = session.link
        out.turn = session.turn
        out.queued = session.queued
        out.plan = session.plan
        out.contextUsed = session.contextUsed
        out.tokens = session.tokens
        out.background = session.background
        out.permissions = session.permissions
        out.models = session.models.map {
            ModelState(id: $0.id, name: $0.name, detail: $0.detail, efforts: $0.efforts)
        }
        out.modelID = session.modelID
        out.effort = session.effort
        out.attachments = session.attachments.map { attachment($0) }
        out.commandToConfirm = session.commandToConfirm
        out.parent = session.parent
        out.chatID = session.chatID
        out.canKeep = session.canKeep
        out.modes = session.modes
        out.modeID = session.modeID
        out.workspaceID = session.workspaceID
        out.engineID = session.engineID
        out.abilities = session.abilities
        out.undone = session.undone
        out.staleDeny = session.staleDeny
        out.stalePolicy = session.stalePolicy
        out.startedBy = session.startedBy
        out.usedTokens = session.usedTokens
        out.maxTokens = session.maxTokens
        out.commands = session.commands
        return out
    }

    static func words(_ problem: AgentsProblem) -> String {
        switch problem {
        case .offline: L("The server didn't answer. Check your connection.")
        case .unsure: L("The computer didn't answer. It may have happened: look before trying again.")
        case .computerOffline: L("The computer is offline.")
        case .notSupported: L("This computer can't do that.")
        case .askChanged: L("What is asked has changed. Look at it again.")
        case .alreadyAnswered: L("It was already answered.")
        case .server(let text): text
        case .other: L("Something went wrong.")
        }
    }

    static func words(_ notice: AgentsNotice) -> String {
        // The server's words, else what to do.
        if notice.what == .keepOwn {
            if case .server(let text) = notice.problem { return text }
            return L("Could not keep the session as its own. Try again.")
        }
        let what = switch notice.what {
        case .send: L("Couldn't send your message.")
        case .stop: L("Couldn't stop the session.")
        case .rename: L("Couldn't rename the session.")
        case .delete: L("Couldn't delete the session.")
        case .keepOwn: ""
        case .answer: L("Couldn't send your answer.")
        case .setting: L("Couldn't change the setting.")
        case .withdraw: L("Couldn't withdraw the message.")
        case .attach: L("Couldn't attach the file.")
        case .open: L("Couldn't open the session.")
        case .compact: L("Couldn't compact the session.")
        case .undo: L("Couldn't undo the turn.")
        }
        return what + " " + words(notice.problem)
    }
}
