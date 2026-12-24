import CereaCore
import Combine
import Foundation

/// Finding a server: the requests, made through a web view.
extension Discovery {
    /// The page asked for was not served: a sign-in portal in front answered somewhere else.
    private struct Redirected: Error { let to: URL }
    private struct Status: Error { let code: Int }

    @MainActor
    private static func json(_ url: URL) async throws -> [String: Any] {
        let f = try await WebFetcher().fetch(url)
        if f.finalURL.path != url.path || Server.origin(of: f.finalURL) != Server.origin(of: url) {
            throw Redirected(to: f.finalURL)
        }
        guard f.status == 200 else { throw Status(code: f.status) }
        guard f.text.utf8.count <= 64 * 1024,
              let obj = try JSONSerialization.jsonObject(with: Data(f.text.utf8)) as? [String: Any] else {
            throw ServerError("unreadable")
        }
        return obj
    }

    /// Asks the server who it is; throws why it is not a Cerea.
    @MainActor
    static func probe(_ address: URL) async throws -> Server {
        let host = address.host ?? "that address"
        let facts: [String: Any]
        do { facts = try await json(address.appendingPathComponent("galopin/enroll.json")) }
        catch let u as UntrustedCertificate { throw u }
        catch let r as Redirected {
            // A sign-in portal in front (Authelia and the like) answers before Cerea can speak. Take
            // the address as it is: the window does the sign-in, and the portal's host may load there.
            return try behindPortal(address, redirectedTo: r.to)
        }
        catch let s as Status where s.code == 401 || s.code == 403 {
            return Server(address: address, idp: address, name: host)
        }
        catch {
            debugLog("PROBE failed \(loggable(address)): \(loggable(error))")
            throw ServerError("\(host) did not answer like a Cerea. Check the address, including a path such as /chat if your Cerea has one.")
        }
        let idp = try signInOrigin(facts, host: host)
        var name = host
        if let m = try? await json(address.appendingPathComponent("manifest.webmanifest")),
           let n = m["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty {
            name = String(n.trimmingCharacters(in: .whitespaces).prefix(80))
        }
        return Server(address: address, idp: idp, name: name)
    }

    /// The user types a site; the Cerea may live under a path. First candidate that answers wins:
    /// as typed, the manifest's start page, then /chat. A typed path is the only one tried.
    @MainActor
    static func discover(_ input: String) async throws -> Server {
        let typed = try normalize(input)
        if !(typed.path.isEmpty || typed.path == "/") { return try await probe(typed) }
        let start = (try? await json(typed.appendingPathComponent("manifest.webmanifest")))?["start_url"] as? String
        var firstError: Error?
        for c in try candidates(for: typed, startURL: start) {
            do { return try await probe(c) }
            catch let u as UntrustedCertificate { throw u }
            catch { firstError = firstError ?? error }
        }
        throw firstError ?? ServerError("Could not reach that address.")
    }
}

@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var server: Server?
    private let key = "server.v1"

    init() {
        #if DEBUG
        if let a = ProcessInfo.processInfo.environment["CEREA_DEBUG_DISCOVER"] {
            let pin = ProcessInfo.processInfo.environment["CEREA_DEBUG_PIN"]
            Task { @MainActor in
                do {
                    let u1 = try Discovery.normalize(a)
                    if let pin { CertPins.pin(CertPins.hostKey(u1.host ?? "", u1.port), pin) }
                    let found = try await Discovery.discover(a)
                    debugLog("DISCOVER ok \(loggable(found.address)), signs in at \(loggable(found.idp))")
                } catch { debugLog("DISCOVER error: \(loggable(error))") }
            }
        }
        if let a = ProcessInfo.processInfo.environment["CEREA_DEBUG_SERVER"], let u = URL(string: a) {
            if let fp = ProcessInfo.processInfo.environment["CEREA_DEBUG_PIN"] { CertPins.pin(CertPins.hostKey(u.host ?? "", u.port), fp) }
            server = Server(address: u, idp: u, name: "debug"); return
        }
        #endif
        if let d = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(Server.self, from: d) { server = s }
    }

    func save(_ s: Server) {
        server = s
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: key)
    }

    func forget() {
        CertPins.clear()
        server = nil
        UserDefaults.standard.removeObject(forKey: key)
    }
}
