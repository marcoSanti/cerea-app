import CereaCore
import Foundation
import SwiftUI

/// One agent session on screen: the live transcript, folded from the server's update stream.
@MainActor
final class AgentTranscript: ObservableObject {
    let api: API
    let session: AgentSession
    @Published private var fold = AgentFold()
    var items: [AgentItem] { fold.items }
    var running: Bool { fold.running }
    var loaded: Bool { fold.loaded }
    var hasEarlier: Bool { fold.hasEarlier }
    @Published var error: String?
    @Published var needsReauth = false
    @Published var certificateToTrust: UntrustedCertificate?
    var onUnauthorized: (() -> Void)?
    var onActivity: (() -> Void)?

    private var task: Task<Void, Never>?
    private var lastEventId: String?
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
                    case .reauth: needsReauth = true; fold.loaded = true; task = nil; return
                    case .unauthorized: onUnauthorized?(); task = nil; return
                    case .certificate(let u): certificateToTrust = u; task = nil; return
                    case .http(let code, let msg) where code == 404 || code == 409:
                        self.error = msg.isEmpty ? "That session is not reachable. Is the computer online?" : msg
                        fold.loaded = true; task = nil; return
                    default: break
                    }
                }
                failures += 1
                if failures >= 4 { self.error = error.localizedDescription; fold.loaded = true; task = nil; return }
            }
            try? await Task.sleep(nanoseconds: UInt64(min(failures + 1, 5)) * 1_000_000_000)
        }
    }

    private func read(_ bytes: URLSession.AsyncBytes) async throws {
        var reader = ServerSentEventReader(lastEventId: lastEventId)
        for try await byte in bytes {
            guard let e = reader.feed(byte) else { continue }
            if e.event == "reauth_required" { needsReauth = true; throw CancellationError() }
            guard e.event == "update" || e.event == "message",
                  let o = try? JSONSerialization.jsonObject(with: Data(e.data.utf8)) as? [String: Any] else { continue }
            if fold.apply(o) { onActivity?() }
            lastEventId = e.id
        }
    }

    // MARK: Sending and answering

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        localCount += 1
        let id = "local\(localCount)"
        fold.addPending(text, id: id)
        Task {
            do { try await api.codeSend(device: session.deviceId, id: session.id, text: text); onActivity?() }
            catch { fold.remove(id); fail(error) }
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
}
