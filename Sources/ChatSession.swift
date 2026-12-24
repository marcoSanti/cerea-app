import CereaCore
import Foundation
import SwiftUI

/// One conversation on screen: its messages, and the turn being generated.
@MainActor
final class ChatSession: ObservableObject {
    let api: API
    @Published private(set) var conversationId: String?
    @Published private(set) var title = ""
    @Published private(set) var modelId = ""
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isStreaming = false
    @Published private(set) var activity: String?
    @Published private(set) var loading = false
    @Published var error: String?
    @Published var certificateToTrust: UntrustedCertificate?

    private var rootId = ""
    private var task: Task<Void, Never>?
    private var generationId = ""
    /// Called when the list in the sidebar is out of date (a new chat, a new title).
    var onChanged: (() -> Void)?
    var onUnauthorized: (() -> Void)?

    init(api: API, conversationId: String?, modelId: String) {
        self.api = api; self.conversationId = conversationId; self.modelId = modelId
    }

    func setModel(_ id: String) { if conversationId == nil { modelId = id } }

    func load() async {
        guard let id = conversationId else { return }
        loading = messages.isEmpty
        defer { loading = false }
        do { apply(try await api.conversation(id)) } catch { fail(error) }
    }

    private func apply(_ c: ConversationData) {
        title = c.title; modelId = c.model.isEmpty ? modelId : c.model
        rootId = c.rootMessageId; messages = c.path
    }

    private func fail(_ e: Error) {
        if let a = e as? APIError {
            if case .unauthorized = a { onUnauthorized?(); return }
            if case .certificate(let u) = a { certificateToTrust = u; return }
        }
        if (e as? URLError)?.code == .cancelled { return }
        error = e.localizedDescription
    }

    func send(_ text: String, files: [Attachment] = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !files.isEmpty, !isStreaming else { return }
        if conversationId == nil && modelId.isEmpty { error = "No model is available to answer. Try again in a moment."; return }
        error = nil; isStreaming = true; activity = nil
        generationId = UUID().uuidString.lowercased()
        let gen = generationId
        task = Task { [weak self] in
            guard let self else { return }
            do {
                var cid = self.conversationId
                if cid == nil {
                    let made = try await self.api.createConversation(model: self.modelId)
                    cid = made.id; self.conversationId = made.id; self.rootId = made.rootMessageId
                    self.onChanged?()
                }
                guard let conv = cid else { return }
                let parent = self.messages.last?.id ?? self.rootId
                self.messages.append(ChatMessage(id: "local-user", role: .user, content: text, files: files.map { FileRef(name: $0.name, mime: $0.mime) }))
                self.messages.append(ChatMessage(id: "local-assistant", role: .assistant, content: ""))
                let bytes = try await self.api.send(conversationId: conv, parentId: parent, text: text, generationId: gen, files: files)
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    self.handle(line)
                }
            } catch { self.fail(error) }
            self.isStreaming = false; self.activity = nil
            // The server's copy is the truth: real message ids, the final text and a title.
            await self.load()
            self.onChanged?()
        }
    }

    func stop() {
        guard isStreaming, let id = conversationId else { return }
        let seen = messages.last?.content.count ?? 0
        let gen = generationId
        Task { await api.stop(conversationId: id, generationId: gen, seen: seen) }
    }

    private func handle(_ line: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let d = t.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let type = o["type"] as? String else { return }
        guard let i = messages.indices.last, messages[i].id == "local-assistant" else { return }
        switch type {
        case "stream":
            activity = nil
            messages[i].content += (o["token"] as? String) ?? ""
        case "finalAnswer":
            if let text = o["text"] as? String { messages[i].content = text }
            messages[i].interrupted = o["interrupted"] as? Bool ?? false
            activity = nil
        case "reasoning":
            activity = "Thinking…"
            if let tok = o["token"] as? String { messages[i].reasoning += tok }
        case "title":
            if let s = o["title"] as? String { title = s }
        case "tool":
            if o["subtype"] as? String == "call", let c = o["call"] as? [String: Any], let n = c["name"] as? String {
                activity = "Using \(n.replacingOccurrences(of: "_", with: " "))…"
            }
        case "status":
            if o["status"] as? String == "error" { error = (o["message"] as? String) ?? "The reply failed." }
        case "elicitation", "codeExecution":
            activity = "This step needs a decision. Open the chat in the web view to answer."
        default: break
        }
    }

    func cancel() { task?.cancel() }
}
