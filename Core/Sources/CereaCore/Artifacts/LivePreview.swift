import Foundation

/// When a drawn artifact is drawn again while it is written, as in the web's ArtifactPanel: a drawing
/// or a diagram at most once a second, a page when the writing pauses for a second and no script is
/// half written. Components and slides are drawn when they are whole.
public enum LivePreview {
    public static let interval = 1.0

    public static func isLive(_ kind: ArtifactKind) -> Bool { kind == .svg || kind == .mermaid || kind == .html }

    /// Seconds to wait before drawing what has arrived; nil: not this, wait for more.
    /// `sinceLast`: since the last drawing, nil before the first.
    public static func delay(kind: ArtifactKind, content: String, complete: Bool, sinceLast: Double?) -> Double? {
        if complete { return 0 }
        guard isLive(kind) else { return nil }
        if kind == .html {
            guard scriptsBalanced(content) else { return nil }
            return sinceLast == nil ? 0 : interval
        }
        return max(0, interval - (sinceLast ?? interval))
    }

    public static func scriptsBalanced(_ html: String) -> Bool {
        func count(_ pattern: String) -> Int {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
            return expression.numberOfMatches(in: html, range: NSRange(html.startIndex..., in: html))
        }
        return count(#"<script(?=[\s>/])"#) <= count(#"</script(?=[\s>]|$)"#)
    }
}
