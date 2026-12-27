import Foundation

/// The page of the formatted document editor (`Editor/`, built into `Mac/Resources/Editor`): what it
/// may be served, what it may say to the app, and how its text and the app's stay one. The web view is
/// the app's (`Shared/EditorWebView.swift`). The document is content the assistant may have written,
/// so everything the page says is checked and bounded here.
public enum EditorPage {
    /// The name of the handler the page posts to.
    public static let messageName = "cereaEditor"
    /// A longer document is edited as Markdown only: typing in the formatted editor would not be
    /// comfortable. Lists and tables are what costs; `Editor/test/run.mjs` times a key in a document of
    /// this size, which takes about 100 ms with them and a fraction of that in running text.
    public static let longest = 100_000
    /// Whether the formatted editor takes this text.
    public static func fits(_ text: String) -> Bool { text.utf8.count <= longest }
    /// The most one message may carry of text.
    static let textLimit = 4_000_000
    static let copyLimit = 1_000_000

    /// What an address of the editor's scheme stands for.
    public enum Asset: Equatable, Sendable {
        /// A file of the bundle, by its path inside it.
        case file(path: String, mimeType: String)
        /// A picture of the document, by its content hash.
        case picture(sha256: String)
    }

    private static let files = [
        "index.html": "text/html", "editor.js": "text/javascript", "mermaid.js": "text/javascript", "editor.css": "text/css",
    ]

    /// Nil for anything the page is not served: only `cerea-sealed://page/` and only these names.
    public static func asset(_ url: URL) -> Asset? {
        guard url.scheme == SealedPolicy.scheme, url.host == "page", url.query == nil else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.first == "" else { return nil }
        switch parts.count {
        case 2:
            return files[parts[1]].map { .file(path: parts[1], mimeType: $0) }
        case 3 where parts[1] == "picture":
            let hash = parts[2]
            let hex = hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            return hex ? .picture(sha256: hash) : nil
        case 3 where parts[1] == "fonts":
            let name = parts[2]
            guard name.hasSuffix(".woff2"), name.dropLast(6).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
            else { return nil }
            return .file(path: "fonts/" + name, mimeType: "font/woff2")
        default:
            return nil
        }
    }

    /// What the page says. Anything else, and anything too long, is dropped.
    public enum Message: Equatable, Sendable {
        /// The page's script runs.
        case loaded
        /// The document of this number is shown.
        case ready(doc: Int)
        /// The document of this number could not be shown.
        case openFailed(doc: Int)
        /// Something was typed that is not sent yet. `seq` rises with all the page says of its text.
        case pending(doc: Int, seq: Int)
        case changed(doc: Int, seq: Int, markdown: String)
        /// The text has grown past what one message may carry.
        case tooLong(doc: Int, seq: Int)
        /// A picture added by hand, to be stored.
        case picture(id: Int, name: String, data: Data)
        /// A picture that was not taken.
        case pictureProblem(LiveProblem)
        /// A link the user asked to open.
        case link(String)
        /// The user copied a code block.
        case copy(String)
        case error(String)

        public init?(_ body: Any) {
            guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
            func text(_ key: String, _ limit: Int) -> String? {
                guard let value = body[key] as? String, value.utf8.count <= limit else { return nil }
                return value
            }
            switch type {
            case "loaded":
                self = .loaded
            case "ready":
                guard let doc = body["doc"] as? Int else { return nil }
                self = .ready(doc: doc)
            case "openFailed":
                guard let doc = body["doc"] as? Int else { return nil }
                self = .openFailed(doc: doc)
            case "pending":
                guard let doc = body["doc"] as? Int, let seq = body["seq"] as? Int else { return nil }
                self = .pending(doc: doc, seq: seq)
            case "changed":
                guard let doc = body["doc"] as? Int, let seq = body["seq"] as? Int, let markdown = body["markdown"] as? String
                else { return nil }
                self = markdown.utf8.count <= EditorPage.textLimit
                    ? .changed(doc: doc, seq: seq, markdown: markdown) : .tooLong(doc: doc, seq: seq)
            case "picture":
                // Base64 is four characters for three bytes.
                guard let id = body["id"] as? Int, let name = text("name", 1_000),
                      let encoded = text("data", RasterPicture.limit / 3 * 4 + 8),
                      let data = Data(base64Encoded: encoded), data.count <= RasterPicture.limit else { return nil }
                self = .picture(id: id, name: Self.fileName(name), data: data)
            case "pictureProblem":
                switch text("problem", 20) {
                case "too_large": self = .pictureProblem(.tooLarge)
                case "unsupported": self = .pictureProblem(.unsupportedFile)
                case "failed": self = .pictureProblem(.other)
                default: return nil
                }
            case "link":
                guard let href = text("href", 4_096) else { return nil }
                self = .link(href)
            case "copy":
                guard let copied = text("text", EditorPage.copyLimit) else { return nil }
                self = .copy(copied)
            case "error":
                self = .error(String((body["message"] as? String ?? "").prefix(500)))
            default:
                return nil
            }
        }

        /// A name for a file in a folder of the app's: the last part only, never a way elsewhere.
        static func fileName(_ name: String) -> String {
            let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            let clean = String(last.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(80))
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return clean.isEmpty ? "picture" : clean
        }
    }

    /// Which text the page shows, so that what it says about an earlier one is not taken for the
    /// document's, and a text that changed elsewhere is not written over.
    public struct Sync: Equatable, Sendable {
        /// The number of the document the page was last given.
        public private(set) var doc = 0
        /// The text the page and the app last agreed on.
        public private(set) var known: String?

        public init() {}

        /// The highest number heard of what the page says of its text.
        private var seq = 0

        /// Whether this is about the shown document and not older than what was heard before: an
        /// answer that was long on its way says nothing any more.
        public mutating func hears(doc: Int, seq: Int) -> Bool {
            guard doc == self.doc, seq >= self.seq else { return false }
            self.seq = seq
            return true
        }

        /// The page is to be given this text; returns its number.
        public mutating func give(_ text: String) -> Int {
            doc += 1
            known = text
            return doc
        }

        /// The app's text is not what the page shows.
        public func changedElsewhere(_ text: String) -> Bool { known != text }

        /// What the page holds now; returns the app's new text, or nil when the text stays as it is.
        public mutating func take(doc: Int, markdown: String, over text: String) -> String? {
            guard doc == self.doc, text == known, markdown != text else { return nil }
            known = markdown
            return markdown
        }
    }
}
