import Foundation

/// The codes the contract names today. A server may send others: then the status decides.
public enum ErrorCode: String, Sendable {
    case invalid_request, invalid_cursor, unauthenticated, invalid_token, reauth_required, forbidden,
         forbidden_origin, file_withheld, not_found, method_not_allowed, conflict, too_many_uploads, gone,
         precondition_failed, already_answered, no_longer_waiting, limit_reached, body_too_large,
         file_too_large, unsupported_media_type, unsupported_file_type, range_not_satisfiable, rate_limited,
         `internal`, upstream_error, unavailable, gateway_unavailable, upstream_timeout, settings_too_large
    /// Of the user's computers. `computer_offline`: nothing was done; `computer_did_not_answer`: it
    /// may have been.
    case computer_offline, computer_did_not_answer, computer_not_confirmed, not_supported_by_computer,
         refused_by_computer, approval_changed
    /// Of sending (ADR 0169, section 7).
    case reply_running, send_mismatch, id_in_use, message_not_found, model_gone
    /// The app's own: an answer it could not read.
    case bad_response
}

/// A request the server refused. Transport and sign-in failures are `SignInError`s.
///
/// `detail` is the server's text for the user. It may quote what the user wrote, so it is left out
/// of every description: show it, never log it.
public struct APIError: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
                        CustomReflectable, LocalizedError {
    public var status: Int
    public var code: Open<ErrorCode>
    public var detail: String
    public var requestID: String?
    /// Seconds.
    public var retryAfter: TimeInterval?
    /// For `invalid_request`.
    public var fields: [String]
    /// What a code adds (`commit_failed`: what the hooks printed). May hold the user's text.
    public var details: [String: JSONValue]
    /// The code is Cerea's own word. False when it was made from the status alone: a proxy in front of a
    /// server that is starting answers 404 too.
    public var named = true

    public init(status: Int, code: Open<ErrorCode>, detail: String = "", requestID: String? = nil,
                retryAfter: TimeInterval? = nil, fields: [String] = [], details: [String: JSONValue] = [:]) {
        self.status = status; self.code = code; self.detail = detail
        self.requestID = requestID; self.retryAfter = retryAfter; self.fields = fields
        self.details = details
    }

    public var description: String {
        // A code is the server's, so it is not copied unbounded.
        let code = String(code.raw.prefix(40).filter { $0.isLetter || $0 == "_" })
        return "APIError \(status) \(code)" + (requestID.map { " (request \($0.prefix(64)))" } ?? "")
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
    public var errorDescription: String? { "The server refused the request (\(description))." }

    /// From an answer of 400 or more: the problem document when there is one.
    static func from(status: Int, data: Data, retryAfter: TimeInterval?) -> APIError {
        struct Problem: Decodable {
            var code: String?, detail: String?, requestId: String?, fields: [String]?
            var details: [String: JSONValue]?
        }
        let p = try? decodeJSON(Problem.self, from: data)
        let fallback: ErrorCode = switch status {
        case 401: .invalid_token
        case 403: .forbidden
        case 404: .not_found
        case 409: .conflict
        case 410: .gone
        case 413: .body_too_large
        case 415: .unsupported_media_type
        case 429: .rate_limited
        case 502, 503, 504: .unavailable
        case 500...: .internal
        default: .invalid_request
        }
        var error = APIError(status: status, code: Open(raw: p?.code ?? fallback.rawValue), detail: p?.detail ?? "",
                             requestID: p?.requestId, retryAfter: retryAfter, fields: p?.fields ?? [], details: p?.details ?? [:])
        error.named = p?.code != nil
        return error
    }

    static func unreadable(status: Int) -> APIError { APIError(status: status, code: Open(.bad_response)) }
}
