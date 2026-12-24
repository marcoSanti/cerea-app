import CereaCore
import SwiftUI

struct ChatDetailView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var session: ChatSession
    let openWeb: () -> Void
    @State private var text = ""
    @State private var attachments: [Attachment] = []
    @State private var attachError: String?
    @FocusState private var focused: Bool

    private var isEmptyNew: Bool { session.conversationId == nil && session.messages.isEmpty }
    private let column: CGFloat = 760

    var body: some View {
        ZStack {
            Color.pageBg.ignoresSafeArea()
            if isEmptyNew { greeting } else { conversation }
        }
        .navigationTitle(isEmptyNew ? "" : (session.title.isEmpty ? "New chat" : session.title))
        .inlineTitle()
        .toolbar {
            if session.conversationId != nil {
                ToolbarItem(placement: .barTrailing) {
                    Menu {
                        Text(modelName)
                        Button("Open in web view", systemImage: "safari", action: openWeb)
                    } label: { Image(systemName: "ellipsis").foregroundStyle(Color.inkMuted) }
                }
            }
        }
        .task {
            if session.modelId.isEmpty { session.setModel(app.defaultModel) }
            await session.load()
            #if DEBUG
            if let paths = ProcessInfo.processInfo.environment["CEREA_DEBUG_ATTACH"] {
                for path in paths.split(separator: ",") {
                    let url = URL(fileURLWithPath: String(path)), data = (try? Data(contentsOf: url)) ?? Data()
                    if let mime = AttachmentRules.mime(for: url) {
                        if mime.hasPrefix("image/"), let n = AttachmentRules.normalizedImage(data, name: url.lastPathComponent) { attachments.append(Attachment(name: n.name, mime: n.mime, data: n.data)) }
                        else { attachments.append(Attachment(name: url.lastPathComponent, mime: mime, data: data)) }
                    }
                }
            }
            if session.conversationId == nil, let t = ProcessInfo.processInfo.environment["CEREA_DEBUG_SEND"] {
                for _ in 0..<50 where session.modelId.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
                session.send(t, files: attachments); attachments = []
            }
            #endif
        }
        .onChange(of: app.defaultModel, initial: true) { _, v in if session.modelId.isEmpty { session.setModel(v) } }
        .alert("Certificate not trusted or changed", isPresented: Binding(
            get: { session.certificateToTrust != nil }, set: { if !$0 { session.certificateToTrust = nil } }
        ), presenting: session.certificateToTrust) { u in
            Button("Cancel", role: .cancel) {}
            Button("Trust") { CertPins.pin(u.hostKey, u.fingerprint); session.certificateToTrust = nil }
        } message: { u in Text("\(u.hostKey)\n\n\(u.fingerprint)") }
    }

    private var modelName: String { app.models.first { $0.id == session.modelId }?.name ?? session.modelId }

    // MARK: A new chat: the greeting, and the composer in the middle of the page.

    private var greeting: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 80)
                Text(greetingText)
                    .font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                composer
                let examples = app.models.first { $0.id == session.modelId }?.examples.prefix(4) ?? []
                if !examples.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(Array(examples), id: \.self) { ex in
                            Button { session.send(ex.prompt) } label: {
                                Text(ex.title).font(.system(size: 15)).foregroundStyle(Color.inkMuted).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.vertical, 12)
                                    .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
                                    .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.line, lineWidth: 1))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if let e = session.error { Text(e).font(.footnote).foregroundStyle(Color.danger) }
            }
            .frame(maxWidth: column).frame(maxWidth: .infinity).padding(.horizontal, 24)
        }
        .dismissesKeyboardOnScroll()
    }

    private var greetingText: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Good evening" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        let first = app.userName.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
    }

    // MARK: A conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if session.loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                        ForEach(session.messages) { m in
                            MessageRow(message: m, streaming: session.isStreaming && m.id == "local-assistant", activity: session.activity)
                                .id(m.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: column).frame(maxWidth: .infinity)
                    .padding(.horizontal, 24).padding(.vertical, 20)
                }
                .dismissesKeyboardOnScroll()
                .onChange(of: session.messages.last?.content) { _, _ in if session.isStreaming { proxy.scrollTo("bottom") } }
                .onChange(of: session.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
            }
            if let e = session.error {
                Text(e).font(.footnote).foregroundStyle(Color.danger)
                    .frame(maxWidth: column, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 4)
            }
            composer.frame(maxWidth: column).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.bottom, 12).padding(.top, 4)
        }
    }

    // MARK: The composer: one rounded card, the model on the left, send on the right.

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    private var multimodal: Bool { app.models.first { $0.id == session.modelId }?.multimodal ?? false }

    private var composer: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty { AttachmentStrip(attachments: $attachments) }
            if let e = attachError { Text(e).font(.system(size: 13)).foregroundStyle(Color.danger).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4) }
            TextField("Message Cerea", text: $text, axis: .vertical)
                .font(.system(size: 17)).lineLimit(1...10).focused($focused).textFieldStyle(.plain)
                .padding(.horizontal, 4)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    submit(); return .handled
                }
            HStack(spacing: 8) {
                AttachButton(attachments: $attachments, multimodal: multimodal, error: $attachError)
                modelChip
                Spacer()
                Button(action: session.isStreaming ? { session.stop() } : submit) {
                    Image(systemName: session.isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background((session.isStreaming || canSend) ? Color.brandSolid : Color.inkFaint.opacity(0.4), in: Circle())
                }
                .buttonStyle(.plain).disabled(!session.isStreaming && !canSend)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).stroke(Color.line, lineWidth: 1))
        .liftedShadow()
        .contentShape(RoundedRectangle(cornerRadius: Radius.card))
        .onTapGesture { focused = true }
    }

    @ViewBuilder private var modelChip: some View {
        if session.conversationId == nil && app.models.count > 1 {
            Menu {
                Picker("Model", selection: Binding(get: { session.modelId }, set: { session.setModel($0) })) {
                    ForEach(app.models) { Text($0.name).tag($0.id) }
                }
            } label: { chipLabel(chevron: true) }
        } else {
            chipLabel(chevron: false)
        }
    }

    private func chipLabel(chevron: Bool) -> some View {
        HStack(spacing: 5) {
            Text(modelName).font(.system(size: 14)).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)) }
        }
        .foregroundStyle(Color.inkMuted)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.hoverFill, in: Capsule())
    }

    private func submit() {
        guard !session.isStreaming, canSend else { return }
        let t = text, files = attachments
        text = ""; attachments = []; attachError = nil
        session.send(t, files: files)
    }
}

struct MessageRow: View {
    let message: ChatMessage
    var streaming = false
    var activity: String? = nil
    @State private var copied = false

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 72)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.files.isEmpty { FileChips(files: message.files) }
                    if !message.content.isEmpty {
                        Text(message.content).font(.system(size: 17)).foregroundStyle(Color.ink).textSelection(.enabled)
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .background(Color.selectedFill, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if message.content.isEmpty && message.reasoning.isEmpty {
                    if streaming { Thinking(label: activity) }
                } else {
                    ReplyBubbles(content: message.content, reasoning: message.reasoning, streaming: streaming)
                    if streaming, let a = activity, !message.content.isEmpty { Thinking(label: a) }
                }
                if !streaming && !message.content.isEmpty {
                    HStack(spacing: 14) {
                        Button { copyText(message.content); copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                        ShareLink(item: message.content) { Image(systemName: "square.and.arrow.up") }
                        if message.interrupted { Text("Stopped").font(.system(size: 12)) }
                    }
                    .font(.system(size: 14)).foregroundStyle(Color.inkFaint).buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Shown only while a reply is being made.
struct Thinking: View {
    var label: String?
    @State private var on = false
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(Color.inkFaint).frame(width: 6, height: 6)
                        .opacity(on ? 1 : 0.3).animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.15), value: on)
                }
            }
            if let label { Text(label).font(.system(size: 14)).foregroundStyle(Color.inkFaint) }
        }
        .onAppear { on = true }
    }
}
