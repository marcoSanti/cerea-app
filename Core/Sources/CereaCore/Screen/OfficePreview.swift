import Foundation

/// Office files are shown as the server's PDF of them, as on the web. This says which files that
/// is, and what stands in the panel while and after it is asked for.
public enum OfficePreview {
    /// The endings the server converts: its `officeFormats.ts`.
    public static let endings: Set<String> = [
        "doc", "docx", "docm", "dot", "dotx", "dotm", "odt", "ott", "fodt", "rtf", "wpd", "wps", "pages",
        "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm", "ods", "ots", "fods", "numbers",
        "ppt", "pptx", "pptm", "pot", "potx", "potm", "pps", "odp", "otp", "fodp", "key",
        "odg", "vsd", "vsdx", "pub",
    ]

    public static func makes(_ name: String) -> Bool {
        endings.contains((name as NSString).pathExtension.lowercased())
    }

    /// One PDF asked for. An answer counts only for the request it was given to.
    public struct Request: Hashable, Sendable {
        public var ref: FileVersionRef
        /// Another for each content of the version.
        public var content: String
        /// Raised by "Try Again".
        public var tries: Int

        public init(ref: FileVersionRef, content: String, tries: Int = 0) {
            self.ref = ref; self.content = content; self.tries = tries
        }

        /// The leaf is only how the ids were read: a new message asks for nothing anew.
        public static func == (a: Request, b: Request) -> Bool {
            a.ref.conversationID == b.ref.conversationID && a.ref.fileID == b.ref.fileID
                && a.ref.versionID == b.ref.versionID && a.content == b.content && a.tries == b.tries
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(ref.conversationID)
            hasher.combine(ref.fileID)
            hasher.combine(ref.versionID)
            hasher.combine(content)
            hasher.combine(tries)
        }
    }

    public enum Answer: Equatable, Sendable {
        case made(URL)
        /// The server draws none of this file: asking again would not help.
        case cannot
        /// Busy, too slow or not reached: asking again may help.
        case failed
        case withheld, gone
    }

    public struct Answered: Equatable, Sendable {
        public var request: Request
        public var answer: Answer
        public init(_ request: Request, _ answer: Answer) { self.request = request; self.answer = answer }
    }

    public enum Shown: Equatable, Sendable {
        case opening
        case pdf(URL)
        /// The Mac's own preview, said to be simplified.
        case simplified(tryAgain: Bool)
        case withheld, gone
    }

    /// `offered`: the server makes previews (`serverPreviews`). `wanted`: the file on screen, nil
    /// while it is not yet known which content it has.
    public static func shown(offered: Bool, wanted: Request?, answered: Answered?) -> Shown {
        guard offered else { return .simplified(tryAgain: false) }
        guard let wanted, let answered, answered.request == wanted else { return .opening }
        return switch answered.answer {
        case .made(let url): .pdf(url)
        case .cannot: .simplified(tryAgain: false)
        case .failed: .simplified(tryAgain: true)
        case .withheld: .withheld
        case .gone: .gone
        }
    }

    /// What a failed request says. A server without the route answers `not_found`.
    public static func answer(for error: any Error) -> Answer {
        guard let error = error as? APIError else { return .failed }
        return switch error.code.known {
        case .file_withheld: .withheld
        case .gone: .gone
        case .not_found, .unsupported_file_type, .unsupported_media_type, .file_too_large, .body_too_large: .cannot
        case .unavailable, .upstream_timeout, .upstream_error, .rate_limited, .internal, .bad_response: .failed
        default: error.status >= 500 ? .failed : .cannot
        }
    }
}
