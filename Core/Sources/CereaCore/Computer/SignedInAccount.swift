// Whose sign-in galopin's browser round ended in. The credentials it saves hold tokens and no
// identity, so the sign-in provider is asked with the access token, as OpenID Connect provides for.
// Nothing read here is logged or kept.
#if os(macOS) || os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SignedInAccount {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private final class Box: @unchecked Sendable { var data: Data? }

    static func safe(_ address: String) -> URL? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              url.user == nil, url.password == nil,
              scheme == "https" || (scheme == "http" && ServerProbe.isLoopback(host)) else { return nil }
        return url
    }

    /// The address the provider knows the signed-in user by; nil when it can't be told. Blocks, at
    /// most about two timeouts: call it off the main thread.
    static func email(credentialsFile: String, timeout: TimeInterval = 6) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: credentialsFile)),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let issuer = saved["issuer"] as? String, let token = saved["access_token"] as? String, !token.isEmpty,
              let discovery = safe(Pairing.trimSlashes(issuer) + "/.well-known/openid-configuration") else { return nil }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func object(_ request: URLRequest) -> [String: Any]? {
            var request = request
            request.timeoutInterval = timeout
            let done = DispatchSemaphore(value: 0)
            let box = Box()
            session.dataTask(with: request) { data, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200 { box.data = data }
                done.signal()
            }.resume()
            guard done.wait(timeout: .now() + timeout + 1) == .success, let data = box.data,
                  data.count <= 256 * 1024 else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let found = object(URLRequest(url: discovery))?["userinfo_endpoint"] as? String,
              let endpoint = safe(found) else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return object(request).flatMap(email(userinfo:))
    }

    static func email(userinfo: [String: Any]) -> String? {
        guard userinfo["email_verified"] as? Bool != false, let email = userinfo["email"] as? String,
              !email.isEmpty else { return nil }
        return email
    }

    /// Only two addresses that are both known and differ say it is someone else.
    static func differs(_ theirs: String?, from mine: String?) -> Bool {
        guard let theirs, let mine, !theirs.isEmpty, !mine.isEmpty else { return false }
        return theirs.caseInsensitiveCompare(mine) != .orderedSame
    }
}
#endif
