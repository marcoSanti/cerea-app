import CereaCore
import Foundation
import SwiftUI

/// The Agents tab's state: the user's paired computers, the workspaces and sessions on the chosen one.
@MainActor
final class AgentsModel: ObservableObject {
    @Published var devices: [AgentDevice] = []
    @Published var deviceId: String? { didSet { UserDefaults.standard.set(deviceId, forKey: "agents.device") } }
    @Published var workspaces: [AgentWorkspace] = []
    @Published var sessions: [AgentSession] = []
    @Published var selection: String?
    @Published var loading = false
    @Published var loaded = false
    @Published var error: String?
    @Published var needsReauth = false
    @Published var starting = false
    var api: API?
    var onUnauthorized: (() -> Void)?
    private var transcripts: [String: AgentTranscript] = [:]
    private var poll: Task<Void, Never>?

    init() { deviceId = UserDefaults.standard.string(forKey: "agents.device") }

    var device: AgentDevice? { devices.first { $0.id == deviceId } }
    var selected: AgentSession? { sessions.first { $0.id == selection } }

    func transcript(for s: AgentSession) -> AgentTranscript? {
        if let t = transcripts[s.id] { return t }
        guard let api else { return nil }
        let t = AgentTranscript(api: api, session: s)
        t.onUnauthorized = { [weak self] in self?.onUnauthorized?() }
        t.onActivity = { [weak self] in Task { await self?.refreshSessions() } }
        transcripts[s.id] = t
        return t
    }

    func load() async {
        guard let api else { return }
        loading = true; error = nil
        defer { loading = false; loaded = true }
        do {
            devices = try await api.codeDevices()
            if device == nil { deviceId = (devices.first { $0.online } ?? devices.first)?.id }
            needsReauth = false
            await loadDevice()
        } catch { fail(error) }
    }

    func choose(_ id: String) async {
        deviceId = id; selection = nil; workspaces = []; sessions = []
        transcripts = [:]
        await loadDevice()
    }

    private func loadDevice() async {
        guard let api, let d = device else { return }
        guard d.online else { error = "\(d.name) is offline."; return }
        do {
            async let w = api.codeWorkspaces(d.id), s = api.codeSessions(d.id)
            workspaces = try await w; sessions = Self.sorted(try await s)
            error = nil
        } catch { fail(error) }
    }

    func refreshSessions() async {
        guard let api, let d = device, d.online, let s = try? await api.codeSessions(d.id) else { return }
        sessions = Self.sorted(s)
    }

    func startPolling() {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                await self?.refreshSessions()
            }
        }
    }
    func stopPolling() { poll?.cancel(); poll = nil }

    func create(workspace: AgentWorkspace, posture: String) async {
        guard let api, let d = device else { return }
        starting = true; defer { starting = false }
        let provider = d.backends.first ?? "opencode"
        do {
            let s = try await api.codeCreate(device: d.id, workspace: workspace.id, provider: provider, posture: posture)
            sessions.insert(s, at: 0); selection = s.id
        } catch { fail(error) }
    }

    func archive(_ s: AgentSession) async {
        guard let api else { return }
        do { try await api.codeArchive(device: s.deviceId, id: s.id)
            sessions.removeAll { $0.id == s.id }; transcripts[s.id]?.stop(); transcripts[s.id] = nil
            if selection == s.id { selection = nil }
        } catch { fail(error) }
    }

    func workspace(_ id: String) -> AgentWorkspace? { workspaces.first { $0.id == id } }

    private static func sorted(_ s: [AgentSession]) -> [AgentSession] {
        s.filter { !$0.isChild }.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    private func fail(_ e: Error) {
        if let a = e as? APIError {
            switch a {
            case .reauth: needsReauth = true; return
            case .unauthorized: onUnauthorized?(); return
            default: break
            }
        }
        if (e as? URLError)?.code == .cancelled { return }
        error = e.localizedDescription
    }
}

extension API {
    func codeArchive(device: String, id: String) async throws {
        _ = try await perform(request("POST", "/api/v2/code/v1/agents/\(id)/archive", query: [URLQueryItem(name: "device", value: device)],
                                      body: Data("{}".utf8), contentType: "application/json"))
    }
}
