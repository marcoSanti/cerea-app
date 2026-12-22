import Foundation
import SwiftUI

struct AgentQuestion: Hashable {
    struct Field: Hashable { let name: String; let title: String; let detail: String; let options: [String]; let multiple: Bool }
    let fields: [Field]
}

struct AgentItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case user(String, pending: Bool)
        case text(String)
        case reasoning(String)
        case tool(name: String, summary: String, state: ToolState, input: String, output: String)
        case plan(goal: String, steps: [(String, String)])
        case approval(title: String, tool: String, detail: String, readOnly: Bool, reviewing: Bool, child: String?, answer: String?)
        case question(message: String, AgentQuestion, child: String?, answer: String?)
        case notice(String)

        static func == (a: Kind, b: Kind) -> Bool { String(describing: a) == String(describing: b) }
    }
    enum ToolState { case running, done, failed }
    let id: String
    var kind: Kind
    static func == (a: AgentItem, b: AgentItem) -> Bool { a.id == b.id && a.kind == b.kind }
}

/// One agent session on screen: the live transcript, folded from the server's update stream.
@MainActor
final class AgentTranscript: ObservableObject {
    let api: API
    let session: AgentSession
    @Published private(set) var items: [AgentItem] = []
    @Published private(set) var running = false
    @Published private(set) var loaded = false
    @Published private(set) var hasEarlier = false
    @Published var error: String?
    @Published var needsReauth = false
    @Published var certificateToTrust: UntrustedCertificate?
    var onUnauthorized: (() -> Void)?
    var onActivity: (() -> Void)?

    private var task: Task<Void, Never>?
    private var lastEventId: String?
    private var seenUserIds = Set<String>()
    private var repeatedUser = false
    private var localCount = 0

    init(api: API, session: AgentSession) { self.api = api; self.session = session }

    deinit { task?.cancel() }

    // MARK: Connection

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func stop() { task?.cancel(); task = nil }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                let bytes = try await api.codeStream(device: session.deviceId, id: session.id, lastEventId: lastEventId)
                failures = 0; error = nil
                try await read(bytes)
            } catch {
                if Task.isCancelled { return }
                if let a = error as? APIError {
                    switch a {
                    case .reauth: needsReauth = true; loaded = true; task = nil; return
                    case .unauthorized: onUnauthorized?(); task = nil; return
                    case .certificate(let u): certificateToTrust = u; task = nil; return
                    case .http(let code, let msg) where code == 404 || code == 409:
                        self.error = msg.isEmpty ? "That session is not reachable. Is the computer online?" : msg
                        loaded = true; task = nil; return
                    default: break
                    }
                }
                failures += 1
                if failures >= 4 { self.error = error.localizedDescription; loaded = true; task = nil; return }
            }
            try? await Task.sleep(nanoseconds: UInt64(min(failures + 1, 5)) * 1_000_000_000)
        }
    }

    /// Server-sent events: `id:`, `event:` and `data:` lines; the data is one line of JSON.
    private func read(_ bytes: URLSession.AsyncBytes) async throws {
        var line = [UInt8](), event = "", id: String?
        for try await b in bytes {
            if b != 10 { line.append(b); continue }
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines); line.removeAll(keepingCapacity: true)
            if text.isEmpty { event = ""; id = nil }
            else if text.hasPrefix("id:") { id = text.dropFirst(3).trimmingCharacters(in: .whitespaces) }
            else if text.hasPrefix("event:") { event = text.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            else if text.hasPrefix("data:") {
                let data = Data(text.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                if event == "reauth_required" { needsReauth = true; throw CancellationError() }
                if event == "update" || event.isEmpty, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    fold(o)
                    if let id { lastEventId = id }
                }
            }
        }
    }

    // MARK: Fold

    private func upsert(_ id: String, _ kind: AgentItem.Kind) {
        if let i = items.lastIndex(where: { $0.id == id }) { items[i].kind = kind } else { items.append(AgentItem(id: id, kind: kind)) }
    }

    private func fold(_ u: [String: Any]) {
        switch u["type"] as? String ?? "" {
        case "reset": items = []; seenUserIds = []; repeatedUser = false; running = false
        case "historyDone": loaded = true
        case "historyMeta": hasEarlier = u["hasMore"] as? Bool ?? false
        case "messageBoundary":
            guard (u["role"] as? String) == "user", let mid = u["messageId"] as? String else { break }
            repeatedUser = seenUserIds.contains(mid); seenUserIds.insert(mid)
        case "user":
            if repeatedUser { repeatedUser = false; break }
            let text = u["text"] as? String ?? ""
            if let i = items.firstIndex(where: { if case .user(let t, true) = $0.kind { return t == text } else { return false } }) {
                items[i].kind = .user(text, pending: false)   // the machine's echo of what was just sent
            } else {
                items.append(AgentItem(id: "u\(items.count)-\(UUID().uuidString.prefix(6))", kind: .user(text, pending: false)))
            }
        case "stream":
            let token = u["token"] as? String ?? "", part = u["partId"] as? String
            if let last = items.last, case .text(let t) = last.kind, last.id == "t:\(part ?? "-")" { items[items.count - 1].kind = .text(t + token) }
            else { items.append(AgentItem(id: "t:\(part ?? "-")", kind: .text(token))) }
            if items.dropLast().contains(where: { $0.id == items.last!.id }) { items[items.count - 1] = AgentItem(id: "t:\(part ?? "-")#\(items.count)", kind: items.last!.kind) }
        case "reasoning":
            let token = u["token"] as? String ?? ""
            if let last = items.last, case .reasoning(let t) = last.kind { items[items.count - 1].kind = .reasoning(t + token) }
            else { items.append(AgentItem(id: "r\(items.count)", kind: .reasoning(token))) }
        case "tool": tool(u)
        case "plan":
            let steps = (u["steps"] as? [[String: Any]] ?? []).map { ($0["step"] as? String ?? "", $0["status"] as? String ?? "pending") }
            upsert("p:\(u["uuid"] as? String ?? "plan")", .plan(goal: u["goal"] as? String ?? "", steps: steps))
        case "elicitation": elicitation(u)
        case "turnState":
            let s = u["state"] as? String ?? ""
            running = s == "running" || s == "waiting-permission"
            if s == "error", let e = u["error"] as? String, !e.isEmpty { items.append(AgentItem(id: "e\(items.count)", kind: .notice(e))) }
            onActivity?()
        default: break
        }
    }

    private func tool(_ u: [String: Any]) {
        guard let uuid = u["uuid"] as? String else { return }
        let id = "tool:\(uuid)"
        var name = "tool", input = "", output = "", state = AgentItem.ToolState.running
        if case .tool(let n, _, let s, let i, let o)? = items.first(where: { $0.id == id })?.kind { name = n; input = i; output = o; state = s }
        func take(_ call: [String: Any]?) {
            guard let call else { return }
            name = call["name"] as? String ?? name
            if let p = call["parameters"] as? [String: Any], !p.isEmpty { input = Self.pretty(p) }
        }
        switch u["subtype"] as? String ?? "" {
        case "call": take(u["call"] as? [String: Any])
        case "result":
            let r = u["result"] as? [String: Any]
            take(r?["call"] as? [String: Any])
            state = (r?["status"] as? String) == "error" ? .failed : .done
            output = Self.outputText(r?["outputs"] as? [[String: Any]] ?? [], error: r?["message"] as? String)
        case "error": state = .failed; output = u["message"] as? String ?? "Failed"
        default: return
        }
        let params = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any]
        upsert(id, .tool(name: name, summary: Self.summary(name, params), state: state, input: input, output: output))
    }

    private func elicitation(_ u: [String: Any]) {
        if (u["subtype"] as? String) == "resolved" {
            guard let eid = u["elicitationId"] as? String else { return }
            let answer = (u["action"] as? String) == "accept" ? "Allowed" : "Declined"
            let id = "ask:\(eid)"
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            switch items[i].kind {
            case .approval(let t, let tool, let d, let ro, let rv, let c, _): items[i].kind = .approval(title: t, tool: tool, detail: d, readOnly: ro, reviewing: rv, child: c, answer: answer)
            case .question(let m, let q, let c, _): items[i].kind = .question(message: m, q, child: c, answer: answer)
            default: break
            }
            return
        }
        guard let r = u["request"] as? [String: Any], let eid = r["elicitationId"] as? String else { return }
        let child = r["childSessionId"] as? String
        let message = r["message"] as? String ?? "Needs your approval"
        if let ta = r["toolApproval"] as? [String: Any] {
            let args = ta["args"] as? [String: Any] ?? [:]
            upsert("ask:\(eid)", .approval(title: message, tool: ta["tool"] as? String ?? "", detail: Self.pretty(args),
                                           readOnly: r["readOnly"] as? Bool ?? false, reviewing: r["reviewing"] as? Bool ?? false,
                                           child: child, answer: nil))
        } else {
            let fields = (r["fields"] as? [[String: Any]] ?? []).compactMap { f -> AgentQuestion.Field? in
                guard let n = f["name"] as? String else { return nil }
                return .init(name: n, title: f["title"] as? String ?? "", detail: f["description"] as? String ?? "",
                             options: (f["options"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String },
                             multiple: f["multiple"] as? Bool ?? false)
            }
            upsert("ask:\(eid)", .question(message: message, AgentQuestion(fields: fields), child: child, answer: nil))
        }
    }

    // MARK: Sending and answering

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        localCount += 1
        items.append(AgentItem(id: "local\(localCount)", kind: .user(text, pending: true)))
        running = true
        Task {
            do { try await api.codeSend(device: session.deviceId, id: session.id, text: text); onActivity?() }
            catch { items.removeAll { $0.id == "local\(localCount)" }; fail(error) }
        }
    }

    func cancel() { Task { do { try await api.codeCancel(device: session.deviceId, id: session.id) } catch { fail(error) } } }

    func decide(_ itemId: String, requestId: String, _ decision: String, child: String?) {
        Task {
            do { try await api.codeReply(device: session.deviceId, id: session.id, requestId: requestId, decision: decision, child: child) }
            catch { fail(error) }
        }
    }

    func answer(requestId: String, accept: Bool, answers: [[String]], child: String?) {
        Task {
            do { try await api.codeQuestionReply(device: session.deviceId, id: session.id, requestId: requestId, accept: accept, answers: answers, child: child) }
            catch { fail(error) }
        }
    }

    private func fail(_ e: Error) {
        if let a = e as? APIError {
            switch a {
            case .reauth: needsReauth = true; return
            case .unauthorized: onUnauthorized?(); return
            case .certificate(let u): certificateToTrust = u; return
            default: break
            }
        }
        error = e.localizedDescription
    }

    // MARK: Text helpers

    static func pretty(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    static func summary(_ name: String, _ p: [String: Any]?) -> String {
        guard let p else { return name }
        for key in ["command", "filePath", "path", "pattern", "url", "query", "description", "prompt"] {
            if let v = p[key] as? String, !v.isEmpty { return v.replacingOccurrences(of: "\n", with: " ") }
        }
        return ""
    }

    static func outputText(_ outputs: [[String: Any]], error: String?) -> String {
        var parts: [String] = []
        for o in outputs {
            if let s = o["output"] as? String ?? o["text"] as? String ?? o["content"] as? String { parts.append(s) }
            else if let d = try? JSONSerialization.data(withJSONObject: o) { parts.append(String(decoding: d, as: UTF8.self)) }
        }
        if let error, parts.isEmpty { parts.append(error) }
        let all = parts.joined(separator: "\n")
        return all.count > 4000 ? String(all.prefix(4000)) + "\n…" : all
    }
}
