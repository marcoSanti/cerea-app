import Foundation

/// A long paste is attached as a file instead of filling the message field.
public enum LongPaste {
    /// As long as this and more: the web interface's limit.
    public static let characters = 3984

    public static func isLong(_ text: String) -> Bool { text.utf16.count >= characters }

    /// The name says what kind of text it is, where the start gives it away.
    public static func isJSON(_ text: String) -> Bool {
        let first = text.first { !$0.isWhitespace }
        return first == "{" || first == "["
    }
}
