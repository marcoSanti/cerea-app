import Foundation

/// What an artifact is, as the web's `src/lib/utils/artifacts.ts` reads it.
public enum ArtifactKind: String, Sendable, CaseIterable {
    case html, svg, code, markdown, react, mermaid, table, slides

    private static let aliases: [String: ArtifactKind] = [
        "html": .html, "text/html": .html,
        "svg": .svg, "image/svg+xml": .svg,
        "code": .code, "application/vnd.ant.code": .code,
        "markdown": .markdown, "md": .markdown, "text/markdown": .markdown,
        "react": .react, "jsx": .react, "tsx": .react, "application/vnd.ant.react": .react,
        "mermaid": .mermaid, "application/vnd.ant.mermaid": .mermaid,
        "slides": .slides, "deck": .slides, "application/vnd.cerea.slides": .slides,
        "table": .table, "csv": .table, "text/csv": .table,
    ]

    public static func normalize(_ type: String?) -> ArtifactKind {
        guard let type, !type.isEmpty else { return .code }
        return aliases[type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? .code
    }

    /// A page drawn in the sealed web view.
    public var isDrawn: Bool { [.html, .svg, .react, .mermaid, .slides].contains(self) }
}

private let languageEndings: [String: String] = [
    "python": "py", "javascript": "js", "typescript": "ts", "java": "java", "c": "c", "cpp": "cpp", "c++": "cpp",
    "csharp": "cs", "go": "go", "rust": "rs", "ruby": "rb", "php": "php", "swift": "swift", "kotlin": "kt",
    "bash": "sh", "shell": "sh", "sql": "sql", "json": "json", "yaml": "yaml", "css": "css", "scss": "scss", "html": "html",
]

/// Whether a slides artifact is HTML `<section>` slides rather than Markdown.
public func isHTMLDeck(_ content: String) -> Bool {
    content.range(of: #"<section[\s>]"#, options: [.regularExpression, .caseInsensitive]) != nil
}

/// The name an artifact is saved under, safe to hand to the disk.
public func artifactFileName(identifier: String, kind: ArtifactKind, language: String?, content: String) -> String {
    let ending: String = switch kind {
    case .html: "html"
    case .svg: "svg"
    case .markdown: "md"
    case .slides: isHTMLDeck(content) ? "html" : "md"
    case .mermaid: "mmd"
    case .table: "csv"
    case .react: "jsx"
    case .code: languageEndings[language?.lowercased() ?? ""] ?? "txt"
    }
    return safeFileName(identifier + "." + ending)
}

/// A name from the server, as one safe file name. Here, not on the engine: the iPad and iPhone
/// builds have no engine.
func safeFileName(_ name: String) -> String {
    var out = String(name.map { "/\\:".contains($0) || $0.isNewline ? "_" : $0 })
        .filter { $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.properties.generalCategory != .format } }
    while out.hasPrefix(".") { out.removeFirst() }
    // A name may be 255 bytes; a partial download adds its own ending. The end, with the type, stays.
    while out.utf8.count > 200 { out.removeFirst() }
    while out.hasPrefix(".") { out.removeFirst() }
    return out.isEmpty ? "file" : out
}
