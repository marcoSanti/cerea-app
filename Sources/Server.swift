import Foundation

/// A Cerea deployment the user chose. Only `origin` and `idp` may load in the app's window.
struct Server: Codable, Equatable {
    var address: URL      // scheme, host and base path, no trailing slash
    var idp: URL          // sign-in provider's origin
    var name: String

    var origin: String { Server.origin(of: address) }

    /// The server's host, the sign-in host, and sibling hosts of the same domain (auth.x.org beside chat.x.org).
    func allowsHost(_ host: String) -> Bool {
        let h = host.lowercased()
        let hosts = [address.host, idp.host].compactMap { $0?.lowercased() }
        if hosts.contains(h) { return true }
        guard let base = address.host?.lowercased(), !Discovery.isLoopback(base),
              base.range(of: #"^[0-9.]+$"#, options: .regularExpression) == nil else { return false }
        let parts = base.split(separator: ".")
        guard parts.count >= 3 else { return false }
        let parent = parts.suffix(2).joined(separator: ".")
        return h.hasSuffix("." + parent) && (hosts.contains { $0.hasSuffix("." + parent) || $0 == parent })
    }
    var idpOrigin: String { Server.origin(of: idp) }

    static func origin(of url: URL) -> String {
        var s = "\(url.scheme ?? "")://\(url.host ?? "")"
        if let p = url.port { s += ":\(p)" }
        return s
    }
}

struct ServerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ m: String) { message = m }
}

enum Discovery {
    static func isLoopback(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasSuffix(".localhost")
    }

    /// Turns what the user typed into a canonical address, or throws a plain-language error.
    static func normalize(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw ServerError("Enter the address of your Cerea.") }
        if text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) == nil {
            let host = text.split(whereSeparator: { "/:?#".contains($0) }).first.map(String.init) ?? text
            text = (isLoopback(host) ? "http://" : "https://") + text
        }
        guard var c = URLComponents(string: text), let host = c.host, !host.isEmpty else {
            throw ServerError("That is not an address.")
        }
        if c.user != nil || c.password != nil {
            throw ServerError("The address cannot contain a user name or password.")
        }
        guard c.scheme == "https" || (c.scheme == "http" && isLoopback(host)) else {
            throw ServerError("The address must start with https:// (http:// only works for this device).")
        }
        c.query = nil; c.fragment = nil
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url else { throw ServerError("That is not an address.") }
        return url
    }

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
            guard let h = r.to.host, r.to.scheme == "https" || (r.to.scheme == "http" && isLoopback(h)) else {
                throw ServerError("\(host) sent the app to an address that is not secure, so it cannot be used.")
            }
            return Server(address: address, idp: r.to, name: host)
        }
        catch let s as Status where s.code == 401 || s.code == 403 {
            return Server(address: address, idp: address, name: host)
        }
        catch {
            #if DEBUG
            print("PROBE failed", address, error)
            #endif
            throw ServerError("\(host) did not answer like a Cerea. Check the address, including a path such as /chat if your Cerea has one.")
        }
        guard let issuer = facts["issuer"] as? String, facts["clientId"] is String else {
            throw ServerError("\(host) is not a Cerea (it did not give its sign-in settings).")
        }
        guard let iss = URL(string: issuer), let ih = iss.host,
              iss.scheme == "https" || (iss.scheme == "http" && isLoopback(ih)) else {
            throw ServerError("\(host) gave a sign-in address that is not secure, so it cannot be used.")
        }
        var name = host
        if let m = try? await json(address.appendingPathComponent("manifest.webmanifest")),
           let n = m["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty {
            name = String(n.trimmingCharacters(in: .whitespaces).prefix(80))
        }
        return Server(address: address, idp: iss, name: name)
    }

    /// The user types a site; the Cerea may live under a path. First candidate that answers wins:
    /// as typed, the manifest's start page, then /chat. A typed path is the only one tried.
    @MainActor
    static func discover(_ input: String) async throws -> Server {
        let typed = try normalize(input)
        if !(typed.path.isEmpty || typed.path == "/") { return try await probe(typed) }
        var candidates = [typed]
        if let m = try? await json(typed.appendingPathComponent("manifest.webmanifest")),
           let start = m["start_url"] as? String, let u = URL(string: start, relativeTo: typed.appendingPathComponent("")),
           Server.origin(of: u.absoluteURL) == Server.origin(of: typed),
           let first = u.path.split(separator: "/").first {
            candidates.append(try normalize("\(Server.origin(of: typed))/\(first)"))
        }
        candidates.append(try normalize("\(Server.origin(of: typed))/chat"))
        var firstError: Error?
        var seen = Set<URL>()
        for c in candidates where seen.insert(c).inserted {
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
                    print("DISCOVER ok", try await Discovery.discover(a))
                } catch { print("DISCOVER error:", error, (error as NSError).code, (error as NSError).userInfo) }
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
