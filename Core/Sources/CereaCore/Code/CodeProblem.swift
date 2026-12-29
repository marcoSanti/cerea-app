import Foundation

/// What went wrong with a call about code on a computer, in the terms the screens tell apart.
public enum CodeProblem: Error, Equatable, Sendable {
    case offline
    case computerOffline
    /// The computer did not answer: what was asked for may have happened.
    case unsure
    case notSupported
    /// A sign-in of the last 7 days is needed.
    case signIn
    case notFound
    /// The file is not the one that was read.
    case fileChanged
    case worktreeHasChanges
    /// What the commit's hooks printed.
    case commitFailed(output: String, timedOut: Bool)
    /// The computer or the server says why.
    case server(String)
    case other

    static func of(_ error: any Error) -> CodeProblem {
        if let error = error as? SignInError {
            switch error {
            case .reauthRequired: return .signIn
            case .unavailable: return .offline
            default: return .other
            }
        }
        guard let error = error as? APIError else { return .other }
        switch error.code.raw {
        case "computer_offline": return .computerOffline
        case "computer_did_not_answer": return .unsure
        case "not_supported_by_computer": return .notSupported
        case "not_found":
            // Also how a server answers for what it has switched off; it says so in words.
            return error.detail.contains("not turned on") ? .server(error.detail) : .notFound
        case "file_changed": return .fileChanged
        case "worktree_has_changes": return .worktreeHasChanges
        case "commit_failed":
            return .commitFailed(output: error.details["output"]?.string ?? "",
                                 timedOut: error.details["reason"]?.string == "timeout")
        default:
            if error.status == 504 { return .unsure }
            return error.detail.isEmpty ? .other : .server(error.detail)
        }
    }
}

/// How something read on demand stands.
public enum CodePhase: Equatable, Sendable { case loading, ready, failed(CodeProblem) }
