// A file an agent showed with `show_user`: the call's result names it, and never holds its bytes.
#if !os(iOS)
import Foundation

public struct PresentedFile: Hashable, Sendable, Identifiable {
    /// The tool call that showed it.
    public var callID: String
    /// Below the session's folder, with "/".
    public var path: String
    /// `html`, `svg`, `markdown`, `csv`, `mermaid`, `react`, `code`, `slides`, `image`, `pdf` or `file`.
    public var kind: String
    public var title: String?
    public var note: String?
    public var size: Int
    public var revision: String
    public var id: String { callID }
    public init(callID: String, path: String, kind: String, title: String? = nil, note: String? = nil,
                size: Int, revision: String) {
        self.callID = callID; self.path = path; self.kind = kind; self.title = title; self.note = note
        self.size = size; self.revision = revision
    }

    public var fileName: String { String(path.split(separator: "/").last ?? Substring(path)) }
    public var name: String { title ?? fileName }

    /// The kind the chat's artifact views draw it as; nil: a file.
    public var artifactKind: String? {
        switch kind {
        case "html", "svg", "markdown", "mermaid", "react", "code", "slides": kind
        case "csv": "table"
        default: nil
        }
    }

    public var isPage: Bool { kind == "html" || kind == "slides" && ["html", "htm"].contains(Self.ending(path)) }

    /// Text that can be changed here and written back.
    public var isText: Bool { artifactKind != nil }

    static func ending(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    /// Source and plain-text endings the web shows as code.
    private static let code: Set<String> = ["py", "js", "mjs", "ts", "go", "rs", "java", "kt", "c", "h", "cpp", "hpp", "cs", "rb",
                                           "php", "sh", "bash", "zsh", "ps1", "sql", "json", "yaml", "yml", "toml", "ini",
                                           "xml", "css", "scss", "txt", "log"]
    static let textLimit = 2 << 20
    /// A computer names these in `view`; the server reads that and passes them on as the `kind`.
    private static let views: Set<String> = ["mermaid", "react", "code", "slides"]
    private static let kinds: Set<String> = views.union(["html", "svg", "markdown", "csv", "image", "pdf", "file"])

    static func kind(ofPath path: String) -> String {
        let end = ending(path)
        switch end {
        case "html", "htm": return "html"
        case "svg": return "svg"
        case "md", "markdown": return "markdown"
        case "csv": return "csv"
        case "mmd", "mermaid": return "mermaid"
        case "jsx", "tsx": return "react"
        case "png", "jpg", "jpeg", "gif", "webp": return "image"
        case "pdf": return "pdf"
        default: return code.contains(end) ? "code" : "file"
        }
    }

    /// The computer is not trusted: a record is taken only in this shape, else the call stays a row.
    public static func of(_ record: JSONValue, callID: String) -> PresentedFile? {
        guard case .object(let p) = record, let path = p["path"]?.string, !path.isEmpty, path.utf8.count <= 1024,
              !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0.isEmpty }),
              let wire = p["kind"]?.string, kinds.contains(wire),
              let size = Self.count(p["size"]),
              let revision = p["revision"]?.string, !revision.isEmpty, revision.utf8.count <= 200 else { return nil }
        func text(_ key: String, _ most: Int) -> String? {
            let value = p[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? nil : String(value.prefix(most))
        }
        let view = p["view"]?.string.flatMap { views.contains($0) ? $0 : nil }
        let kind = view ?? (wire == "file" && size <= textLimit ? Self.kind(ofPath: path) : wire)
        return PresentedFile(callID: callID, path: path, kind: kind, title: text("title", 120), note: text("note", 500),
                             size: size, revision: revision)
    }

    private static func count(_ value: JSONValue?) -> Int? {
        switch value {
        case .int(let n): n >= 0 ? n : nil
        case .number(let n): n >= 0 && n < 1e15 ? Int(n) : nil
        default: nil
        }
    }

    /// Of a tool update whose call succeeded.
    static func of(_ update: ReplyUpdate) -> PresentedFile? {
        guard let tool = update.tool, let result = tool.result, result.status == "success" else { return nil }
        for output in result.outputs ?? [] {
            if case .object(let out) = output, let record = out["presented"],
               let found = of(record, callID: tool.uuid) { return found }
        }
        return nil
    }
}
#endif
