#if os(macOS) || os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The messages of the terminal's WebSocket.
enum TerminalFrame {
    static let channel = Array("b".utf8)
    /// The most one input frame carries.
    static let inputLimit = 16 * 1024

    static func make(kind: UInt8, offset: UInt64, payload: [UInt8]) -> Data {
        var out: [UInt8] = [kind, UInt8(channel.count)] + channel
        for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: offset >> UInt64(shift))) }
        out += payload
        return Data(out)
    }

    /// The offset and the bytes of an output frame; nil for anything else.
    static func output(_ data: Data) -> (offset: UInt64, payload: [UInt8])? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 1 else { return nil }
        let start = 2 + Int(bytes[1])
        guard bytes[1] >= 1, bytes[1] <= 32, bytes.count >= start + 8 else { return nil }
        let offset = bytes[start..<start + 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return (offset, Array(bytes[(start + 8)...]))
    }
}

public enum TerminalMessage: Sendable {
    case bytes(Data)
    case text(String)
}

/// How a connection ended.
public struct TerminalClosed: Error, Equatable, Sendable {
    /// The WebSocket's close code; nil when the connection was only lost.
    public var code: Int?
    public var reason: String
    /// The HTTP status of a connection that was refused.
    public var status: Int?
    public init(code: Int? = nil, reason: String = "", status: Int? = nil) {
        self.code = code; self.reason = reason; self.status = status
    }
}

public protocol TerminalSocket: Sendable {
    func send(_ message: TerminalMessage) async throws
    /// Throws `TerminalClosed` when nothing more will come.
    func receive() async throws -> TerminalMessage
    func close()
}

public protocol TerminalDialer: Sendable {
    func open(_ url: URL) async -> any TerminalSocket
}

/// The system's WebSocket, trusting what the sign-in trusts. No cookies, no cache, no `Origin`.
struct SystemTerminalDialer: TerminalDialer {
    let trust: ServerTrust?

    func open(_ url: URL) async -> any TerminalSocket { SystemTerminalSocket(url: url, trust: trust) }
}

private final class SystemTerminalSocket: NSObject, TerminalSocket, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private let trust: ServerTrust?

    init(url: URL, trust: ServerTrust?) {
        self.trust = trust
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = 1 << 20
        task.resume()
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

    func send(_ message: TerminalMessage) async throws {
        switch message {
        case .bytes(let data): try await task.send(.data(data))
        case .text(let text): try await task.send(.string(text))
        }
    }

    func receive() async throws -> TerminalMessage {
        do {
            switch try await task.receive() {
            case .data(let data): return .bytes(data)
            case .string(let text): return .text(text)
            @unknown default: return .text("")
            }
        } catch {
            let code = task.closeCode == .invalid ? nil : task.closeCode.rawValue
            let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let status = (task.response as? HTTPURLResponse).map(\.statusCode)
            throw TerminalClosed(code: code, reason: reason, status: status == 101 ? nil : status)
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
#endif
