import CereaCore
import SwiftUI

struct ComposerView: View {
    @Bindable var store: MacStore
    /// Nil: the chat's composer. Else that of the session shown there.
    var place: AgentPlace? = nil
    @State private var height: CGFloat = 20
    @State private var choosingPermissions = false
    @State private var dictation = Dictation()
    @Environment(\.textScale) private var scale

    private var session: SessionState? { place.flatMap { store.session(in: $0) } }

    /// What the draft is kept by.
    private var key: String? { place == nil ? store.selection : session?.draftKey ?? "agent" }

    private var text: Binding<String> {
        let key = key
        return Binding(get: { store.drafts[key] }, set: { store.drafts[key] = $0 })
    }

    private var state: ComposerState { store.composer }

    private var attachments: [AttachmentState] { place == nil ? state.attachments : session?.attachments ?? [] }

    var body: some View {
        VStack(spacing: 8) {
            // Above the box, as what will follow the reply being written.
            if place == nil && !state.waiting.isEmpty {
                QueuedMessagesView(items: state.waiting,
                                   edit: { id in
                                       store.actions.editWaiting(id)
                                       store.focusComposer += 1
                                   },
                                   cancel: { store.actions.cancelWaiting($0) })
            }
            if place == nil, let suggestion = store.apps.suggestion, suggestion.chat == store.selection {
                McpAppSuggestionChip(suggestion: suggestion, store: store)
            }
            box
        }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let wait = session.flatMap({ $0.wait(store.computerStatus($0.ref)) }) {
                Label(waitWords(wait), systemImage: "clock")
                    .textFont(12).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            if let session { SlashSuggestions(store: store, session: session, draft: text) }
            if !attachments.isEmpty {
                Flow(spacing: 8) {
                    ForEach(attachments) { a in
                        FileChip(name: a.name, detail: a.detail, thumbnail: a.thumbnail, problem: a.failed,
                                 remove: { remove(a.id) }, key: a.id)
                    }
                }
            }
            field
            if let problem = dictation.problem {
                Text(problem).textFont(11).foregroundStyle(Color.warn)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            if dictation.busy { DictationBar(dictation: dictation) }
            else if store.sampleDictating {
                DictationRow(levels: (0..<40).map { 0.15 + Double(($0 * 7) % 11) / 14 }, seconds: 12, cancel: {}, done: {})
            } else if place == nil { chatControls } else if let session {
                // The narrow panel has less room for names.
                ViewThatFits(in: .horizontal) {
                    sessionControls(session, compact: false)
                    sessionControls(session, compact: true)
                }
            }
        }
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 9)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.composer, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.composer, style: .continuous).strokeBorder(Color.line))
        .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
        // Another chat is shown in this box: what was said is written down for the one it was said in.
        .onChange(of: key) { old, new in
            // The same chat, only with the id the server gave it.
            if let old, let new, store.renamedChats[new] == old { return }
            if dictation.phase == .recording { dictation.done() }
            else if dictation.phase == .asking { dictation.cancel() }
        }
        .onAppear { Dictation.sweep() }
    }

    private var field: some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(place == nil ? L("Ask anything") : L("Message the agent")).textFont(14).foregroundStyle(Color.inkFaint)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ComposerTextView(text: text, height: $height, fontSize: (14 * scale).rounded(),
                             chat: key ?? "",
                             focus: place == .beside ? store.focusBeside : store.focusComposer,
                             served: place == .beside ? store.servedBesideFocus : store.servedComposerFocus,
                             store: store,
                             claims: place != .beside,
                             onFocus: {
                                 if place == .beside { store.servedBesideFocus = $0 } else { store.servedComposerFocus = $0 }
                             },
                             onSend: { send() },
                             onFiles: { store.attach($0, to: session?.ref) },
                             onPicture: { data, name in
                                 if let ref = session?.ref { store.actions.attachDataToSession(data, name, ref) }
                                 else if place == nil { store.actions.attachData(data, name) }
                             })
                .frame(height: min(max(height, 17 * scale), 180))
        }
        .padding(.horizontal, 4)
    }

    private func send() {
        // As in the web interface, nothing is sent while speaking: the words would miss their message.
        guard !dictation.busy else { return }
        if let place { store.sendToSession(in: place) } else { store.send() }
    }

    private func remove(_ id: String) {
        if let ref = session?.ref { store.agentsActions?.removeAttachment(id, of: ref) }
        else if place == nil { store.actions.removeAttachment(id) }
    }

    private func waitWords(_ wait: SessionState.Wait) -> String {
        switch wait {
        case .offline(let computer): L("\(computer) is offline. Your message waits here until it is back.")
        case .unconfirmed(let computer): L("Confirm \(computer) in the web interface to write to it.")
        case .expired(let computer): L("\(computer) has to be connected again before you can write to it.")
        case .unreachable: L("The session can't be reached. Your message waits here.")
        }
    }

    // MARK: Chat

    private var chatControls: some View {
        HStack(spacing: 4) {
            AddMenu(store: store, draft: text)
            if !state.models.isEmpty {
                ModelMenu(models: state.models, id: state.modelID, effort: state.effort, compact: false,
                          select: { store.actions.selectModel($0) }, selectEffort: { level in
                              if let level, !level.isEmpty { store.actions.selectEffort(level) }
                              else { store.chatActions.defaultEffort?() }
                          },
                          chosen: store.chatActions.defaultEffort == nil ? nil : state.choices.effortChosen)
                    // A choice made now would not be the chosen chat's: so also for those below.
                    .disabled(store.opening)
            }
            ApprovalMenu(store: store).disabled(store.opening)
            if state.choices.knowledgeOffered || !state.choices.knowledge.isEmpty {
                KnowledgeButton(store: store).disabled(store.opening)
            }
            if !state.connectors.isEmpty { connectorMenu.disabled(store.opening) }
            Spacer(minLength: 8)
            micButton
            if state.streaming && state.canQueue {
                stopButton { store.actions.stop() }
                sendButton(stop: false, enabled: store.canSend, help: L("Send now, to be read at the next step or after the reply"))
                sendMenu
            } else {
                sendButton(stop: state.streaming, enabled: state.streaming || store.canSend)
            }
        }
    }

    /// "Stop and send", beside Send while a reply runs.
    private var sendMenu: some View {
        Menu {
            Button(L("Stop and send")) { store.stopAndSend() }.disabled(!store.canSend || dictation.busy)
        } label: {
            Image(systemName: "chevron.down").textFont(9, .semibold).frame(width: 18, height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help(L("More ways to send"))
        .accessibilityLabel(L("More ways to send"))
    }

    private func stopButton(_ stop: @escaping () -> Void) -> some View {
        Button(action: stop) {
            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.ink)
                .frame(width: 30, height: 30)
                .background(Color.hoverFill, in: Circle())
                .overlay(Circle().strokeBorder(Color.line))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("Stop (⌘.)"))
        .accessibilityLabel(L("Stop"))
    }

    /// Where the server writes recordings down: the same for a chat and a session.
    @ViewBuilder private var micButton: some View {
        if state.choices.canTranscribe, store.chatActions.transcribe != nil {
            IconButton(symbol: "mic", label: L("Start dictation"), size: 14) { dictate() }
        }
    }

    private func dictate() {
        guard let transcribe = store.chatActions.transcribe else { return }
        let key = key, place = place
        dictation.start { file, type in
            guard let words = await transcribe(file, type, key), !words.isEmpty, !Task.isCancelled else { return }
            // Into the text it was spoken for, at the caret when that is still on screen. A new chat
            // may have got its id meanwhile.
            let chat = key.flatMap { was in store.renamedChats.first { $0.value == was }?.key } ?? key
            // The caret is the window's box: the one beside a chat keeps none.
            let shown = switch place {
            case nil: store.selection == chat
            case .window?: store.agentSession?.draftKey == chat
            case .beside?: false
            }
            let caret = shown ? store.composerCaret : Int.max
            store.drafts[chat] = DictationText.insert(words, into: store.drafts[chat], at: caret).text
        }
    }

    // MARK: Session

    private func sessionControls(_ session: SessionState, compact: Bool) -> some View {
        let ref = session.ref
        return HStack(spacing: 4) {
            IconButton(symbol: "plus", label: L("Attach files"), size: 14) { pickFiles(store, session: ref) }
            if !session.models.isEmpty {
                ModelMenu(models: session.models, id: session.modelID, effort: session.effort, compact: compact,
                          session: true, select: { store.agentsActions?.setModel($0, of: ref) },
                          selectEffort: { store.agentsActions?.setEffort($0, of: ref) })
            }
            let modes = AgentModes.offered(session.modes, current: session.modeID, engine: session.engineID,
                                           permissions: session.permissions, subagent: session.readOnly)
            if !modes.isEmpty { ModeMenu(store: store, session: session, modes: modes, compact: compact) }
            if let permissions = session.permissions { permissionsButton(permissions, ref: ref, compact: compact) }
            Spacer(minLength: 8)
            if let used = session.contextUsed { ContextButton(store: store, session: session, used: used) }
            micButton
            if session.busy { stopButton { store.agentsActions?.stop(ref) } }
            if session.busy && store.canSend(session) {
                IconButton(symbol: "forward.end.fill", label: L("Stop and Send Now"), size: 12) {
                    store.stopAndSendToSession(in: place ?? .window)
                }
            }
            sendButton(stop: false, enabled: store.canSend(session))
        }
    }

    private func permissionsButton(_ current: AgentPermissions, ref: AgentRef, compact: Bool) -> some View {
        Button { choosingPermissions = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "shield").textFont(12)
                if !compact { Text(permissionName(current)).textFont(12, .medium).fixedSize() }
                Image(systemName: "chevron.down").textFont(8, .semibold)
            }
            .padding(.horizontal, 8).frame(height: 26)
        }
        .buttonStyle(QuietButtonStyle())
        .help(L("Permissions: \(permissionName(current))"))
        .accessibilityLabel(L("Permissions: \(permissionName(current))"))
        .popover(isPresented: $choosingPermissions, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AgentPermissions.allCases, id: \.self) { choice in
                    Button {
                        choosingPermissions = false
                        // Also the one it has: that puts right a session whose mode does not go with it.
                        store.agentsActions?.setPermissions(choice, of: ref)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark").textFont(11, .semibold)
                                .opacity(choice == current ? 1 : 0)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(permissionName(choice)).textFont(13, .medium).foregroundStyle(Color.ink)
                                Text(permissionHelp(choice)).textFont(11).foregroundStyle(Color.inkMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                    }
                    .buttonStyle(RowButtonStyle(selected: false))
                    .accessibilityAddTraits(choice == current ? [.isSelected] : [])
                }
            }
            .padding(6)
            .frame(width: (300 * scale).rounded())
        }
    }

    // MARK: Shared

    private func sendButton(stop: Bool, enabled: Bool, help: String? = nil) -> some View {
        Button {
            if stop { store.actions.stop() } else { send() }
        } label: {
            Image(systemName: stop ? "stop.fill" : "arrow.up")
                .font(.system(size: stop ? 11 : 14, weight: .bold))
                .foregroundStyle(enabled ? Color.white : Color.inkFaint)
                .frame(width: 30, height: 30)
                .background(enabled ? Color.brandSolid : Color.hoverFill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(stop ? L("Stop (⌘.)") : help ?? L("Send (Return)"))
        .accessibilityLabel(stop ? L("Stop") : L("Send"))
    }

    private var connectorMenu: some View {
        let on = state.connectors.filter(\.on).count
        return Menu {
            ForEach(state.connectors) { c in
                Toggle(c.needsSignIn ? L("\(c.name) (sign-in needed)") : c.name,
                       isOn: Binding(get: { c.on }, set: { _ in store.actions.toggleConnector(c.id) }))
                    .disabled(c.locked)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "puzzlepiece.extension").textFont(13)
                if on > 0 { Text(verbatim: "\(on)").textFont(11, .medium).monospacedDigit() }
            }
            .padding(.horizontal, 7).frame(height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help(L("Connectors"))
        .accessibilityLabel(L("Connectors, \(on) on"))
    }
}

/// How full the context window is.
struct ContextMeter: View {
    let used: Double

    var body: some View {
        let share = min(max(used, 0), 1)
        let percent = String(Int((share * 100).rounded()))
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.line, lineWidth: 2)
                Circle().trim(from: 0, to: share)
                    .stroke(share >= 0.9 ? Color.danger : share >= 0.7 ? .warn : .inkMuted,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 13, height: 13)
            Text(verbatim: percent + "%").textFont(11).monospacedDigit().foregroundStyle(Color.inkFaint).fixedSize()
        }
        .padding(.horizontal, 4)
        .help(L("Context used: \(percent)%"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Context used: \(percent)%"))
    }
}

/// The server's effort levels in words; an unknown one is shown as it is.
func effortName(_ level: String) -> String {
    switch level {
    case "off": L("Off")
    case "minimal": L("Minimal")
    case "low": L("Low")
    case "medium": L("Medium")
    case "high": L("High")
    case "xhigh": L("Extra high")
    case "max": L("Max")
    default: level
    }
}
