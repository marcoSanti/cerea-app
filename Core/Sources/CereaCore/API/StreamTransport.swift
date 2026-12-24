import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A response whose body arrives as it is sent. One delegate-based implementation for Apple systems
/// and Linux, which has no `bytes(for:)`. As `SignInHTTP`: no cookies, cache or redirects.
final class StreamTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Failed: Error {}

    private struct Flight {
        var head: CheckedContinuation<HTTPURLResponse, Error>?
        var body: AsyncThrowingStream<Data, Error>.Continuation
    }

    private let lock = NSLock()
    private var flights: [Int: Flight] = [:]
    private var session: URLSession!
    private let trust: ServerTrust?

    init(trust: ServerTrust? = nil) {
        self.trust = trust
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        // Silence is the follower's to notice.
        c.timeoutIntervalForRequest = 3600
        c.timeoutIntervalForResource = 3600
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    private(set) var isInvalidated = false
    /// For the tests, set before any `open`: between the call and its flight, and after a task ended.
    var beforeFlight: (@Sendable () -> Void)?
    var taskEnded: (@Sendable () -> Void)?

    /// The session holds its delegate until it is told to stop.
    func invalidate() {
        isInvalidated = true
        session.invalidateAndCancel()
    }

    /// The head of the answer and its body. Cancelling the calling task, or dropping the body,
    /// ends the connection.
    func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        try Task.checkCancellation()
        var request = request
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 3600
        let task = session.dataTask(with: request)
        var made: AsyncThrowingStream<Data, Error>.Continuation!
        let body = AsyncThrowingStream<Data, Error> { made = $0 }
        made.onTermination = { _ in task.cancel() }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { head in
                beforeFlight?()
                lock.lock()
                flights[task.taskIdentifier] = Flight(head: head, body: made)
                lock.unlock()
                task.resume()
                // Cancelled before the flight was in: the task may have ended already, unheard.
                if Task.isCancelled { abandon(task) }
            }
        } onCancel: {
            task.cancel()
        }
        return (response, body)
    }

    /// Ends a flight from this side. Whoever takes it out resumes its head, so it happens once.
    private func abandon(_ task: URLSessionTask) {
        task.cancel()
        lock.lock()
        let ended = flights.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        ended?.head?.resume(throwing: CancellationError())
        ended?.body.finish(throwing: CancellationError())
    }

    private func flight<T>(_ task: URLSessionTask, _ change: (inout Flight) -> T) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard flights[task.taskIdentifier] != nil else { return nil }
        return change(&flights[task.taskIdentifier]!)
    }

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

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let head = flight(dataTask) { flight in
            defer { flight.head = nil }
            return flight.head
        } ?? nil
        if let response = response as? HTTPURLResponse { head?.resume(returning: response) }
        else { head?.resume(throwing: Failed()) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        _ = flight(dataTask) { $0.body.yield(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let ended = flights.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        // The error can quote the address, so it goes no further.
        ended?.head?.resume(throwing: Failed())
        ended?.body.finish(throwing: error == nil ? nil : Failed())
        taskEnded?()
    }
}
