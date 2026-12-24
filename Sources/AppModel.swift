import CereaCore
import Foundation
import SwiftUI
import WebKit

enum AuthState: Equatable { case checking, signedOut, signedIn(name: String), failed(String) }

enum AppCommand: Equatable { case newChat, searchChats, refresh }

struct WebTarget: Identifiable { let path: String; var id: String { path } }

@MainActor
final class AppModel: ObservableObject {
    let servers = ServerStore()
    @Published private(set) var api: API?
    @Published var auth: AuthState = .checking
    @Published var conversations: [ConvSummary] = []
    @Published var hasMore = false
    @Published var models: [ModelInfo] = []
    @Published var projects: [ProjectInfo] = []
    @Published var agentsEnabled = false
    @Published var userName = ""
    @Published var defaultModel: String = ""
    @Published var search = ""
    @Published var listError: String?
    @Published var certificateToTrust: UntrustedCertificate?
    /// A page of the web app shown in a sheet over the main window.
    @Published var webPage: WebTarget?
    /// What a menu command asked the main window to do.
    @Published var command: AppCommand?
    private var page = 0
    private var servers_cancel: Any?

    var server: Server? { servers.server }

    init() {
        servers_cancel = servers.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.serverChanged() }
        }
        serverChanged()
    }

    private func serverChanged() {
        objectWillChange.send()
        guard let s = servers.server else { webPage = nil; api = nil; auth = .checking; conversations = []; models = []; return }
        if api?.server == s { return }
        api = API(server: s); dropSessions()
        Task { await checkSession() }
    }

    /// `quiet` leaves the screen as it is unless the user turns out to be signed in: the sign-in page
    /// asks after every page load, and must not be torn down by the question.
    func checkSession(quiet: Bool = false) async {
        guard let api else { return }
        if !quiet { auth = .checking }
        do {
            if let u = try await api.user() {
                let name = (u["name"] as? String) ?? (u["username"] as? String) ?? ""
                userName = name
                auth = .signedIn(name: name)
                await refreshAll()
            } else if !quiet { auth = .signedOut }
        } catch let e as APIError {
            if case .certificate(let u) = e { certificateToTrust = u; auth = .failed(e.localizedDescription) }
            else if !quiet { auth = .signedOut }
        } catch { if !quiet { auth = .failed(error.localizedDescription) } }
    }

    func trust(_ u: UntrustedCertificate) {
        CertPins.pin(u.hostKey, u.fingerprint); certificateToTrust = nil
        Task { await checkSession() }
    }

    func refreshAll() async {
        async let m: Void = loadModels()
        async let c: Void = reloadList()
        async let p: Void = loadExtras()
        _ = await (m, c, p)
    }

    func loadExtras() async {
        guard let api else { return }
        async let p = api.projects(); async let a = api.agentsEnabled()
        projects = await p; agentsEnabled = await a
    }

    func loadModels() async {
        guard let api else { return }
        if let list = try? await api.models(), !list.isEmpty { models = list }
        let wanted = await api.defaultModelId()
        defaultModel = models.contains { $0.id == wanted } ? wanted! : (models.first?.id ?? "")
    }

    func reloadList() async {
        guard let api else { return }
        page = 0
        do {
            let r = try await api.conversations(page: 0, query: search)
            conversations = r.items; hasMore = r.hasMore; listError = nil
        } catch { handle(error) }
    }

    func loadMore() async {
        guard let api, hasMore else { return }
        do {
            let r = try await api.conversations(page: page + 1, query: search)
            page += 1; hasMore = r.hasMore
            let known = Set(conversations.map(\.id))
            conversations += r.items.filter { !known.contains($0.id) }
        } catch { handle(error) }
    }

    func delete(_ c: ConvSummary) async {
        guard let api else { return }
        do { try await api.deleteConversation(c.id); conversations.removeAll { $0.id == c.id } }
        catch { handle(error) }
    }

    func rename(_ c: ConvSummary, to title: String) async {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !t.isEmpty, t != c.title else { return }
        do { try await api.rename(c.id, title: String(t.prefix(100))); await reloadList() } catch { handle(error) }
    }

    func handle(_ e: Error) {
        if let a = e as? APIError {
            if case .unauthorized = a { auth = .signedOut; return }
            if case .certificate(let u) = a { certificateToTrust = u; return }
        }
        listError = e.localizedDescription
    }

    /// Sessions live here, not in a view: a view body may run many times and must not make them.
    private var sessions: [String: ChatSession] = [:]

    func session(for key: String) -> ChatSession? {
        if let s = sessions[key] { return s }
        guard let api else { return nil }
        let s = ChatSession(api: api, conversationId: key == "new" ? nil : key, modelId: defaultModel)
        s.onChanged = { [weak self] in Task { await self?.reloadList() } }
        s.onUnauthorized = { [weak self] in self?.auth = .signedOut }
        sessions[key] = s
        return s
    }

    /// The "new" slot got a real id: keep its session under that id and free the slot for the next new chat.
    func adoptNewSession() -> String? {
        guard let s = sessions["new"], let id = s.conversationId else { return nil }
        sessions[id] = s; sessions["new"] = nil
        return id
    }

    var pendingNewId: String? { sessions["new"]?.conversationId }

    func dropSessions() { sessions = [:] }

    /// Copies the web view's cookies that are the server's own for the native calls. The identity
    /// provider's stay in the web view; signing out clears both stores.
    func adoptCookies() async {
        guard let server = api?.server else { return }
        for c in await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        where server.takesCookie(domain: c.domain, path: c.path, secure: c.isSecure) {
            HTTPCookieStorage.shared.setCookie(c)
        }
    }

    /// A portal in front answers discovery before Cerea can, so only the portal's host is stored.
    /// Once past it, Cerea's sign-in settings are readable: keep the provider's host too. Returns
    /// the server as it now is.
    func learnSignInHost() async -> Server? {
        await adoptCookies()
        guard let api, let facts = await api.signInFacts(),
              let origin = try? Discovery.signInOrigin(facts, host: api.server.name),
              let updated = api.server.learning(issuer: origin), self.api === api,
              // Forgotten while asking: `api` follows only later, so saving would bring the server back.
              servers.server == api.server else { return servers.server }
        // The API first: then saving the server is not a change of server, and the sign-in page stays.
        self.api = API(server: updated)
        servers.save(updated)
        return updated
    }

    /// The web view signed in: take its cookies, then ask who we are.
    func adoptWebSession() async {
        _ = await learnSignInHost()     // takes the cookies too
        await checkSession(quiet: true)
    }

    func signOut() async {
        for c in HTTPCookieStorage.shared.cookies ?? [] { HTTPCookieStorage.shared.deleteCookie(c) }
        await CereaWebView.clearData(keepingPins: true)
        webPage = nil; conversations = []; dropSessions(); auth = .signedOut
    }

    func changeServer() async {
        for c in HTTPCookieStorage.shared.cookies ?? [] { HTTPCookieStorage.shared.deleteCookie(c) }
        await CereaWebView.clearData(keepingPins: false)
        servers.forget()
    }
}
