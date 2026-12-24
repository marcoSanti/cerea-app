import CereaCore
import SwiftUI

// MARK: - Sidebar list

struct AgentsList: View {
    @ObservedObject var agents: AgentsModel
    let signIn: () -> Void
    @State private var archiving: AgentSession?

    var body: some View {
        VStack(spacing: 0) {
            if agents.needsReauth {
                notice("Your sign-in is older than 7 days. Agents need a fresh one.", button: "Sign in again", action: signIn)
            } else if !agents.loaded {
                Spacer(); ProgressView(); Spacer()
            } else if agents.devices.isEmpty {
                notice("No computers are paired yet. Pair one from Cerea on the web (Resources → Agents), then refresh.", button: "Refresh", action: { Task { await agents.load() } })
            } else {
                header
                if let e = agents.error { Text(e).font(.system(size: 13)).foregroundStyle(Color.warn).padding(.horizontal, 16).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading) }
                list
            }
        }
        .confirmationDialog("Archive this session?", isPresented: Binding(get: { archiving != nil }, set: { if !$0 { archiving = nil } }), titleVisibility: .visible) {
            Button("Archive", role: .destructive) { if let s = archiving { Task { await agents.archive(s) } }; archiving = nil }
        } message: { Text(archiving?.title ?? "") }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Menu {
                ForEach(agents.devices) { d in
                    Button { Task { await agents.choose(d.id) } } label: {
                        Label(d.name + (d.online ? "" : " (offline)"), systemImage: d.id == agents.deviceId ? "checkmark" : (d.online ? "desktopcomputer" : "poweroff"))
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(agents.device?.online == true ? Color.ok : Color.inkFaint).frame(width: 8, height: 8)
                    Text(agents.device?.name ?? "Computer").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11)).foregroundStyle(Color.inkMuted)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.line))
            }
            Menu {
                if agents.workspaces.isEmpty { Text("No workspaces on this computer") }
                ForEach(agents.workspaces) { w in
                    Menu(w.name) {
                        Button("Plan: read and propose") { Task { await agents.create(workspace: w, posture: "plan") } }
                        Button("Build: make changes") { Task { await agents.create(workspace: w, posture: "build") } }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                    Text(agents.starting ? "Starting…" : "New session").font(.system(size: 15, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Color.ink).padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.hoverFill, in: RoundedRectangle(cornerRadius: Radius.lg))
            }
            .disabled(agents.device?.online != true || agents.starting)
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var groups: [(AgentWorkspace?, String, [AgentSession])] {
        var order: [String] = []; var by: [String: [AgentSession]] = [:]
        for s in agents.sessions { if by[s.workspaceId] == nil { order.append(s.workspaceId) }; by[s.workspaceId, default: []].append(s) }
        return order.map { id in (agents.workspace(id), id, by[id] ?? []) }
    }

    private var list: some View {
        List {
            if agents.sessions.isEmpty && agents.error == nil {
                Text("No sessions yet. Start one above.").font(.system(size: 14)).foregroundStyle(Color.inkMuted).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            ForEach(groups, id: \.1) { ws, id, sessions in
                Section {
                    ForEach(sessions) { s in row(s) }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.system(size: 12))
                        Text(ws?.name ?? id).lineLimit(1)
                        if let b = ws?.branch { Text(b).foregroundStyle(Color.inkFaint).lineLimit(1) }
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkMuted).textCase(nil)
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).tightRows()
        .refreshable { await agents.load() }
    }

    private func row(_ s: AgentSession) -> some View {
        let selected = agents.selection == s.id
        return Button { agents.selection = s.id } label: {
            HStack(spacing: 10) {
                StateDot(state: s.state)
                Text(s.title).font(.system(size: 15)).foregroundStyle(Color.ink).lineLimit(1)
                Spacer(minLength: 4)
                if s.state == .waitingPermission { Text("Needs you").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.warn) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
            .background(selected ? Color.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: Radius.md))
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .contextMenu { Button("Archive", systemImage: "archivebox", role: .destructive) { archiving = s } }
        .swipeActions { Button("Archive", role: .destructive) { archiving = s } }
    }

    private func notice(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "terminal").font(.system(size: 28)).foregroundStyle(Color.inkFaint)
            Text(text).font(.system(size: 14)).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            if let button { Button(button, action: action).buttonStyle(.borderedProminent).tint(Color.brandSolid) }
            Spacer()
        }.padding(.horizontal, 24)
    }
}

struct StateDot: View {
    let state: AgentSession.State
    @State private var pulse = false
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
            .opacity(state == .running && pulse ? 0.35 : 1)
            .onAppear { if state == .running { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } } }
    }
    private var color: Color {
        switch state {
        case .running: return .brandSolid
        case .waitingPermission: return .warn
        case .error: return .danger
        case .done: return .ok
        case .idle: return .inkFaint
        }
    }
}

// MARK: - Session

struct AgentDetailView: View {
    @ObservedObject var agents: AgentsModel
    let openWeb: (String) -> Void
    var body: some View {
        if agents.needsReauth {
            Empty(icon: "lock", text: "Your sign-in is older than 7 days.", sub: "Agents need a fresh sign-in.")
        } else if let s = agents.selected, let t = agents.transcript(for: s) {
            AgentSessionView(agents: agents, session: s, transcript: t, openWeb: openWeb).id(s.id)
        } else {
            Empty(icon: "terminal", text: "Agents", sub: "Pick a session, or start a new one on the left.")
        }
    }
}

struct Empty: View {
    let icon: String, text: String, sub: String
    var body: some View {
        ZStack {
            Color.pageBg.ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 32)).foregroundStyle(Color.inkFaint)
                Text(text).font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.ink)
                Text(sub).font(.system(size: 15)).foregroundStyle(Color.inkMuted)
            }
        }
    }
}

struct AgentSessionView: View {
    @ObservedObject var agents: AgentsModel
    let session: AgentSession
    @ObservedObject var transcript: AgentTranscript
    let openWeb: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !transcript.loaded { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                        if transcript.hasEarlier { Text("Earlier messages are not shown here yet.").font(.system(size: 12)).foregroundStyle(Color.inkFaint) }
                        ForEach(transcript.items) { item in AgentItemView(item: item, transcript: transcript) }
                        if transcript.running { Thinking().id("end") } else { Color.clear.frame(height: 1).id("end") }
                    }
                    .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                    .padding(.horizontal, 20).padding(.vertical, 16)
                }
                .dismissesKeyboardOnScroll()
                .onChange(of: transcript.items.count) { _, _ in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: transcript.loaded) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let e = transcript.error { Text(e).font(.system(size: 13)).foregroundStyle(Color.danger).padding(.horizontal, 20).padding(.bottom, 4) }
            composer
        }
        .background(Color.pageBg.ignoresSafeArea())
        .navigationTitle(session.title).inlineTitle()
        .onAppear { transcript.start() }
        .onDisappear { transcript.stop() }
        .alert("Trust this certificate?", isPresented: Binding(get: { transcript.certificateToTrust != nil }, set: { if !$0 { transcript.certificateToTrust = nil } })) {
            Button("Cancel", role: .cancel) {}
        } message: { Text("The server's certificate changed. Reopen the app to trust it again.") }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message the agent", text: $draft, axis: .vertical)
                .lineLimit(1...8).font(.system(size: 16)).focused($focused).textFieldStyle(.plain)
                .onSubmit(send).submitLabel(.send)
                .padding(.leading, 6).padding(.vertical, 8)
            Button(action: transcript.running && draft.isEmpty ? transcript.cancel : send) {
                Image(systemName: transcript.running && draft.isEmpty ? "stop.fill" : "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.brandSolid.opacity(draft.isEmpty && !transcript.running ? 0.35 : 1), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !transcript.running)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.xxl))
        .overlay(RoundedRectangle(cornerRadius: Radius.xxl).stroke(Color.line))
        .liftedShadow()
        .frame(maxWidth: 760).padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 4)
    }

    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        draft = ""; transcript.send(t)
    }
}

// MARK: - Items

struct AgentItemView: View {
    let item: AgentItem
    @ObservedObject var transcript: AgentTranscript

    var body: some View {
        switch item.kind {
        case .user(let text, let pending):
            HStack { Spacer(minLength: 60)
                Text(text).font(.system(size: 16)).foregroundStyle(Color.ink).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.selectedFill, in: RoundedRectangle(cornerRadius: Radius.xl)).opacity(pending ? 0.6 : 1)
            }
        case .text(let t): ReplyBubbles(content: t, streaming: transcript.running)
        case .reasoning(let t): ReasoningRow(text: t)
        case .tool(let name, let summary, let state, let input, let output): ToolRow(name: name, summary: summary, state: state, input: input, output: output)
        case .plan(let goal, let steps): PlanCard(goal: goal, steps: steps)
        case .approval(let title, let tool, let detail, let readOnly, let reviewing, let child, let answer):
            ApprovalCard(title: title, tool: tool, detail: detail, readOnly: readOnly, reviewing: reviewing, answer: answer) { decision in
                transcript.decide(item.id, requestId: String(item.id.dropFirst(4)), decision, child: child)
            }
        case .question(let message, let q, let child, let answer):
            QuestionCard(message: message, question: q, answer: answer) { accept, answers in
                transcript.answer(requestId: String(item.id.dropFirst(4)), accept: accept, answers: answers, child: child)
            }
        case .notice(let t):
            Label(t, systemImage: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Color.danger)
        }
    }
}

struct ReasoningRow: View {
    let text: String
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(text).font(.system(size: 14)).foregroundStyle(Color.inkMuted).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        } label: { Text("Thinking").font(.system(size: 14)).foregroundStyle(Color.inkMuted) }
        .tint(Color.inkMuted)
    }
}

struct ToolRow: View {
    let name: String, summary: String, state: AgentItem.ToolState, input: String, output: String
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    switch state {
                    case .running: ProgressView().controlSize(.mini)
                    case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.ok)
                    case .failed: Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.danger)
                    }
                    Text(name).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Color.ink)
                    Text(summary).font(.system(size: 13, design: .monospaced)).foregroundStyle(Color.inkMuted).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.inkFaint).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    if !input.isEmpty { mono(input) }
                    if !output.isEmpty { Divider(); mono(output) }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func mono(_ t: String) -> some View {
        Text(t).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.ink).textSelection(.enabled)
    }
}

struct PlanCard: View {
    let goal: String, steps: [(String, String)]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !goal.isEmpty { Text(goal).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink) }
            ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: s.1 == "completed" ? "checkmark.circle.fill" : s.1 == "in_progress" ? "circle.dotted" : s.1 == "skipped" ? "minus.circle" : "circle")
                        .foregroundStyle(s.1 == "completed" ? Color.ok : s.1 == "in_progress" ? Color.brandSolid : Color.inkFaint).font(.system(size: 14))
                    Text(s.0).font(.system(size: 14)).foregroundStyle(s.1 == "completed" ? Color.inkMuted : Color.ink)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ApprovalCard: View {
    let title: String, tool: String, detail: String, readOnly: Bool, reviewing: Bool, answer: String?
    let decide: (String) -> Void
    @State private var sent = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Color.warn)
                Text("Needs your approval").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.warn)
                if readOnly { Text("read-only").font(.system(size: 11)).foregroundStyle(Color.inkMuted) }
            }
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.ink)
            if !detail.isEmpty && detail != "{\n\n}" {
                Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.inkMuted).lineLimit(8)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm))
            }
            if let answer { Text(answer).font(.system(size: 13, weight: .semibold)).foregroundStyle(answer == "Allowed" ? Color.ok : Color.inkMuted) }
            else if reviewing { Label("Being reviewed…", systemImage: "hourglass").font(.system(size: 13)).foregroundStyle(Color.inkMuted) }
            else {
                HStack(spacing: 8) {
                    Button { sent = true; decide("once") } label: { Text("Allow once").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(Color.brandSolid)
                    Button { sent = true; decide("always") } label: { Text("Always allow").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(Color.ink)
                    Button { sent = true; decide("reject") } label: { Text("Deny").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(Color.danger)
                }.disabled(sent)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.warn.opacity(0.4)))
    }
}

struct QuestionCard: View {
    let message: String, question: AgentQuestion, answer: String?
    let reply: (Bool, [[String]]) -> Void
    @State private var picks: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]
    @State private var sent = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("The agent has a question", systemImage: "questionmark.bubble").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.brandSolid)
            ForEach(question.fields, id: \.name) { f in
                VStack(alignment: .leading, spacing: 6) {
                    if !f.title.isEmpty { Text(f.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted) }
                    if !f.detail.isEmpty { Text(f.detail).font(.system(size: 15)).foregroundStyle(Color.ink) }
                    ForEach(f.options, id: \.self) { o in
                        let on = picks[f.name]?.contains(o) == true
                        Button {
                            var s = picks[f.name] ?? []
                            if f.multiple { if on { s.remove(o) } else { s.insert(o) } } else { s = on ? [] : [o] }
                            picks[f.name] = s
                        } label: {
                            HStack { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.brandSolid : Color.inkFaint)
                                Text(o).font(.system(size: 15)).foregroundStyle(Color.ink); Spacer() }
                                .padding(10).background(on ? Color.brandSubtle : Color.sunken, in: RoundedRectangle(cornerRadius: Radius.md))
                        }.buttonStyle(.plain)
                    }
                    TextField("Or type an answer", text: Binding(get: { other[f.name] ?? "" }, set: { other[f.name] = $0 }))
                        .textFieldStyle(.roundedBorder).font(.system(size: 14))
                }
            }
            if let answer { Text(answer).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted) }
            else {
                HStack {
                    Button("Send answer") {
                        sent = true
                        reply(true, question.fields.map { f in
                            let typed = (other[f.name] ?? "").trimmingCharacters(in: .whitespaces)
                            return Array(picks[f.name] ?? []) + (typed.isEmpty ? [] : [typed])
                        })
                    }.buttonStyle(.borderedProminent).tint(Color.brandSolid)
                    Button("Skip") { sent = true; reply(false, []) }.buttonStyle(.bordered).tint(Color.ink)
                }.disabled(sent)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg)).overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.line))
    }
}
