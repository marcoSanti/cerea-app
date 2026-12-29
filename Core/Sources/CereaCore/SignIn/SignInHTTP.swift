import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The requests of sign-in and of the public API: no cookies, no cache, and no redirect is followed,
/// so a token never goes to another host.
final class SignInHTTP: Sendable {
    private let session: URLSession
    private let trust: ServerTrust?
    /// For what sign-in asks itself; a caller's own request keeps its own.
    let timeout: TimeInterval
    /// Sees each request as it is sent, for the tests.
    private let sending: (@Sendable (URLRequest) -> Void)?

    private final class Delegate: NSObject, URLSessionTaskDelegate {
        let trust: ServerTrust?
        init(trust: ServerTrust?) { self.trust = trust }

        #if canImport(Security)
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            ServerTrust.answer(challenge, trust: trust, completionHandler)
        }
        #endif

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    init(timeout: TimeInterval = 10, sending: (@Sendable (URLRequest) -> Void)? = nil, trust: ServerTrust? = nil) {
        self.timeout = timeout
        self.sending = sending
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        self.trust = trust
        session = URLSession(configuration: c, delegate: Delegate(trust: trust), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Throws only when no answer arrived. The caller checks the status, 3xx included.
    ///
    /// `alone`: on a connection of its own, for a request that must not be made twice. The system
    /// repeats some requests (a DELETE among them) by itself when a connection kept open turns out
    /// to be closed, and the caller sees only the second answer.
    func send(_ request: URLRequest, alone: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.httpShouldHandleCookies = false
        sending?(request)
        let session = alone
            ? URLSession(configuration: self.session.configuration, delegate: Delegate(trust: trust), delegateQueue: nil)
            : self.session
        defer { if alone { session.finishTasksAndInvalidate() } }
        #if canImport(FoundationNetworking)
        let (data, response) = try await LinuxRequest().run(request, on: session)
        #else
        let (data, response) = try await session.data(for: request)
        #endif
        guard let http = response as? HTTPURLResponse else { throw SignInError.badResponse(status: 0) }
        return (data, http)
    }

    func postForm(_ url: URL, _ values: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Short, so that a lost refresh can be repeated within the server's 30 seconds.
        request.timeoutInterval = timeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(FormEncoding.encode(values).utf8)
        return try await send(request)
    }
}

#if canImport(FoundationNetworking)
/// `data(for:)` for Linux, where cancelling it just as it ends can deadlock: Foundation cancels while
/// it holds the Swift task's lock, which the ending request needs. Here the cancel is made from elsewhere.
private final class LinuxRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func run(_ request: URLRequest, on session: URLSession) async throws -> (Data, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                let task = session.dataTask(with: request) { data, response, error in
                    if let data, let response, error == nil { return done.resume(returning: (data, response)) }
                    done.resume(throwing: error ?? URLError(.unknown))
                }
                lock.lock()
                self.task = task
                let late = cancelled
                lock.unlock()
                task.resume()
                if late { cancel() }
            }
        } onCancel: {
            cancel()
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        DispatchQueue.global().async { task?.cancel() }
    }
}
#endif

/// `application/x-www-form-urlencoded`: everything but the unreserved characters is percent-encoded.
enum FormEncoding {
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ values: [(String, String)]) -> String {
        values.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// Nil when a name comes twice or the encoding is broken.
    static func decode(_ query: String) -> [String: String]? {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
            guard let name = parts[0] else { return nil }
            let value = parts.count > 1 ? parts[1] : ""
            guard let value, out.updateValue(value, forKey: name) == nil else { return nil }
        }
        return out
    }
}
