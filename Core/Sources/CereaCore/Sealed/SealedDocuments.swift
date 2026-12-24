import Foundation

/// Text put into the pages of a sealed web view.
public enum SealedDocuments {
    /// A string literal for an inline script, with `</` escaped so the HTML parser cannot end it early.
    public static func scriptString(_ source: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [source], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "<!--", with: "<\\!--")
    }
}
