import Foundation

/// The recordings made to dictate, in the temporary folder.
public enum Recordings {
    /// Removes every recording in `directory` but those in `keeping`: each is deleted once it is
    /// written down, so one that is left was cut off.
    public static func sweep(_ directory: URL, keeping: Set<URL> = []) {
        let kept = Set(keeping.map(\.lastPathComponent))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("dictation-") && name.hasSuffix(".m4a") && !kept.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

/// Spoken words put into a message at the caret, with the spaces they need.
public enum DictationText {
    /// `caret` counts UTF-16 units, as text views do. Returns the new text and where the caret goes.
    public static func insert(_ words: String, into text: String, at caret: Int) -> (text: String, caret: Int) {
        let all = text as NSString
        var at = min(max(caret, 0), all.length)
        // Never inside a character made of several units.
        if at < all.length { at = all.rangeOfComposedCharacterSequence(at: at).location }
        let before = all.substring(to: at), after = all.substring(from: at)
        var piece = words
        if let last = before.last, !last.isWhitespace { piece = " " + piece }
        if let first = after.first, !first.isWhitespace, !first.isPunctuation { piece += " " }
        return (before + piece + after, at + (piece as NSString).length)
    }
}
