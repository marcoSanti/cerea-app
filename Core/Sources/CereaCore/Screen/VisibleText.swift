import Foundation

/// Words from elsewhere as they are drawn: every character is seen where it stands.
public enum VisibleText {
    /// Characters that are not seen or that change how others are laid out (format characters, line
    /// and paragraph separators, controls) become `\uXXXX`, as in JSON. Line ends stay with `newlines`.
    public static func escaped(_ text: String, newlines: Bool = false) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (newlines && scalar == "\n") || !isUnseen(scalar) {
                out.append(scalar)
            } else {
                for unit in String(scalar).utf16 {
                    let hex = String(unit, radix: 16, uppercase: true)
                    out.append(contentsOf: ("\\u" + String(repeating: "0", count: 4 - hex.count) + hex).unicodeScalars)
                }
            }
        }
        return String(out)
    }

    private static func isUnseen(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .format, .control, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// The first `count` Unicode scalars. A character can be made of any number of them, so a cap
    /// in characters bounds nothing.
    public static func capped(_ text: String, scalars count: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(count)))
    }
}
