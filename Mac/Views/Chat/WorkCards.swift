import CereaCore
import SwiftUI

/// A transcript the user asked to read, over the chat.
struct ShownWork: Identifiable, Equatable {
    var chat: String
    var subject: WorkTranscriptModel.Subject
    var id: String {
        switch subject {
        case .subAgent(let id): chat + "/agent/" + id
        case .task(let id): chat + "/task/" + id
        }
    }
}

enum WorkWords {
    static func phase(_ phase: LiveWorkPhase) -> String {
        switch phase {
        case .working: L("Working")
        case .waiting: L("Waiting for you")
        case .done: L("Done")
        case .failed: L("Failed")
        case .stopped: L("Stopped")
        case .background: L("Continues in background")
        }
    }

    /// A state as the server names it.
    static func state(_ state: String) -> String {
        switch state {
        case "running": L("Working")
        case "waiting", "needs_user": L("Waiting for you")
        case "done", "completed": L("Done")
        case "failed", "error": L("Failed")
        case "cancelled": L("Cancelled")
        case "interrupted": L("Interrupted")
        case "stopped": L("Stopped")
        case "background": L("Continues in background")
        default: state
        }
    }

    static func icon(_ phase: LiveWorkPhase) -> String {
        switch phase {
        case .working: "clock"
        case .waiting: "hand.raised"
        case .done: "checkmark"
        case .failed: "exclamationmark.triangle"
        case .stopped: "xmark"
        case .background: "list.bullet"
        }
    }

    /// The first words of an answer, without Markdown's marks.
    static func preview(_ text: String) -> String {
        let lines = text.prefix(600).split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("|") }
        let joined = lines.map { $0.drop { "#-*+> ".contains($0) } }.joined(separator: " ")
        return joined.filter { !"*`".contains($0) }
    }
}

/// A helper's card: title, model, what it does now, its steps and its answer. Sub-agents, research
/// and browsing share it.
struct SubAgentView: View {
    let agent: SubAgentState
    private var fold = Fold("agent")
    private var stepsFold = Fold("steps")
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.agentContext) private var session
    @State private var moving = false
    @State private var moveProblem: String?
    private var open: Bool { fold.isOpen(agent.startsOpen) }

    init(agent: SubAgentState) { self.agent = agent }

    private var phase: LiveWorkPhase {
        if let phase = agent.phase { return phase }
        return switch agent.state {
        case .running: .working
        case .waiting: .waiting
        case .done: .done
        case .failed: .failed
        }
    }
    private var live: Bool { phase == .working || phase == .waiting }
    private var symbol: String {
        switch agent.kind {
        case .research: "magnifyingglass"
        case .browse: "globe"
        case .delegate: "person.2"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !open, !live, let preview = (agent.answer ?? agent.failure).map(WorkWords.preview), !preview.isEmpty {
                Text(verbatim: preview).textFont(11)
                    .foregroundStyle(agent.answer == nil ? Color.warn : Color.inkFaint)
                    .lineLimit(2).padding(.horizontal, 12).padding(.bottom, 8)
            }
            actions
            if let moveProblem {
                Text(moveProblem).textFont(11).foregroundStyle(Color.warn).padding(.horizontal, 12).padding(.bottom, 8)
            }
            if open {
                Divider()
                details.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card(radius: Radius.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        Button { fold.set(!open) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).textFont(12).foregroundStyle(Color.inkFaint).frame(width: 16)
                Text(verbatim: agent.title).textFont(13, .medium).lineLimit(1).truncationMode(.tail)
                if let model = agent.model {
                    Text(verbatim: model).textFont(10, design: .monospaced).foregroundStyle(Color.inkFaint)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.sunken, in: RoundedRectangle(cornerRadius: 4))
                        .lineLimit(1).layoutPriority(-1)
                }
                Spacer(minLength: 8)
                if phase == .working { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                else {
                    Image(systemName: WorkWords.icon(phase)).textFont(11)
                        .foregroundStyle(phase == .done ? Color.ok : phase == .failed || phase == .waiting ? Color.warn : Color.inkFaint)
                        .accessibilityHidden(true)
                }
                Text(WorkWords.phase(phase)).textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
                Image(systemName: "chevron.right").textFont(9, .semibold).foregroundStyle(Color.inkFaint)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
    }

    /// The chat whose sub-agents have transcripts to read; browsing has none.
    private var chat: String? { agent.kind == .browse || session != nil ? nil : store?.selection }

    @ViewBuilder private var actions: some View {
        let activity = live ? agent.activity : nil
        if activity != nil || chat != nil || session != nil {
            HStack(spacing: 8) {
                Text(verbatim: activity ?? "").textFont(11).foregroundStyle(Color.inkFaint)
                    .lineLimit(2).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                if phase == .working, agent.kind != .browse, let chat, store?.pages?.sendingMovesHelpers != true {
                    Button(L("Continue in Background")) { toBackground(chat) }
                        .buttonStyle(.link).textFont(11).disabled(moving)
                }
                if let session, let store {
                    Button(L("Open Transcript")) {
                        store.agentsActions?.open(AgentRef(computer: session.ref.computer, agent: agent.id), in: session.place)
                    }
                    .buttonStyle(.link).textFont(11)
                } else if let chat, phase != .background {
                    Button(L("Open Transcript")) { store?.shownWork = ShownWork(chat: chat, subject: .subAgent(agent.id)) }
                        .buttonStyle(.link).textFont(11)
                        .accessibilityLabel(L("Open the transcript of \(agent.title)"))
                } else if chat != nil {
                    Button(L("Background Work")) { store?.present(.list) }.buttonStyle(.link).textFont(11)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
    }

    private func toBackground(_ chat: String) {
        guard let context = store?.pages else { return }
        moving = true
        moveProblem = nil
        Task { @MainActor in
            let client = context.client, id = agent.id
            let answer = await context.attempt { try await client.sendToBackground(subAgent: id, conversation: chat) }
            moving = false
            if case .failure(let problem)? = answer {
                moveProblem = problem == .gone ? L("It has already finished.") : L("It could not be moved to the background. Try again.")
            }
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let place = agent.place { fact(L("Browsing in"), place) }
            if let answer = agent.answer, !answer.isEmpty { MarkdownText(text: answer, size: 13) }
            else if let failure = agent.failure {
                Text(verbatim: failure).textFont(12, design: .monospaced).foregroundStyle(Color.warn)
                    .selectableWhenPointed().fixedSize(horizontal: false, vertical: true)
                    .selectablePart()
            } else if let report = agent.report {
                MarkdownText(text: report, size: 13)
            } else if phase == .working {
                Text(L("No answer yet.")).textFont(12).foregroundStyle(Color.inkFaint)
            }
            if let address = agent.lastAddress { fact(L("Last address"), address) }
            if let left = agent.leftOpen { fact(L("Left open"), left) }
            if !agent.steps.isEmpty {
                Button { stepsFold.set(!stepsFold.isOpen()) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").textFont(9, .semibold)
                            .rotationEffect(.degrees(stepsFold.isOpen() ? 90 : 0))
                        Text(agent.steps.count == 1 ? L("1 step") : L("\(agent.steps.count) steps")).textFont(11)
                    }
                    .foregroundStyle(Color.inkFaint)
                }
                .buttonStyle(.plain)
                .accessibilityValue(stepsFold.isOpen() ? L("Expanded") : L("Collapsed"))
                if stepsFold.isOpen() {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(agent.steps) { step($0) }
                    }
                }
            } else if agent.answer == nil && agent.report == nil && agent.failure == nil && phase != .working {
                Text(L("No steps to show.")).textFont(12).foregroundStyle(Color.inkFaint)
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).textFont(11).foregroundStyle(Color.inkFaint)
            Text(verbatim: value).textFont(12).selectableWhenPointed().lineLimit(3)
        }
        .selectablePart()
    }

    private func step(_ step: ToolCallState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RunIcon(state: step.state, idle: "checkmark").textFont(10).frame(width: 14)
            Text(verbatim: step.summary ?? step.name).textFont(12).foregroundStyle(Color.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            if step.refused { Text(L("refused")).textFont(11).foregroundStyle(Color.inkFaint) }
        }
    }
}

/// "Remembered …", "Forgot …", a file added: what the assistant stored, with a way to take it back.
struct MemoryCard: View {
    let memory: MemoryUpdate
    private var undone = Fold("undone")
    @Environment(MacStore.self) private var store: MacStore?
    @State private var working = false
    @State private var failed = false

    init(memory: MemoryUpdate) { self.memory = memory }

    private var file: Bool { memory.action == "file_added" || memory.action == "file_replaced" }
    private var label: String {
        let base = memory.scope == "knowledge_base" ? memory.knowledgeBaseName : nil
        switch memory.action {
        case "file_added": return base.map { L("Added to \($0)") } ?? L("Added to project files")
        case "file_replaced": return base.map { L("Updated in \($0)") } ?? L("Updated project file")
        case "remembered": return L("Remembered")
        case "forgot": return L("Forgot")
        default: return L("Memory")
        }
    }

    /// The server takes it back from API revision 2 on.
    private var canUndo: Bool { (store?.pages?.revision ?? 0) >= 2 && MemoryUndo(memory) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: file ? "doc.text" : "brain").textFont(11).foregroundStyle(Color.inkFaint)
                Text(label).textFont(12, .medium).foregroundStyle(Color.inkMuted).fixedSize()
                Text(verbatim: memory.text).textFont(12).foregroundStyle(Color.inkFaint)
                    .strikethrough(undone.isOpen()).lineLimit(1).truncationMode(.tail).help(memory.text)
                if let source = memory.source, file {
                    Text(L("from \(source)")).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                if undone.isOpen() {
                    Text(file ? L("Removed") : L("Undone")).textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
                } else if canUndo {
                    Button(file ? L("Remove") : L("Undo"), action: undo).buttonStyle(.link).textFont(11).disabled(working).fixedSize()
                }
            }
            if failed { Text(L("That did not work. Try again.")).textFont(11).foregroundStyle(Color.danger) }
        }
    }

    private func undo() {
        guard let context = store?.pages else { return }
        working = true
        failed = false
        Task { @MainActor in
            let client = context.client, memory = memory
            let answer = await context.attempt { try await client.undoMemory(memory) }
            working = false
            switch answer {
            case .success: undone.set(true)
            case .failure: failed = true
            case nil: break
            }
        }
    }
}
