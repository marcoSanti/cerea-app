import Foundation

/// Text of an approval, where every character must be seen: controls that reorder or hide text and
/// characters that draw nothing are written out as ⟨U+202E⟩.
public enum PlainText {
    public static func visible(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            if scalar == "\n" || scalar == "\t" { out.append(scalar); continue }
            // A Windows line end.
            if scalar == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { continue }
            if hidden(scalar) && !partOfEmoji(scalars, i) {
                out.append(contentsOf: String(format: "⟨U+%04X⟩", Int(scalar.value)).unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Arguments written as JSON, with the line breaks and tabs inside their strings shown as such, so
    /// that a change or a script reads as lines. The lines that follow stand further in than the one
    /// they belong to, and every quote of the string stays escaped, so that none of them can pass for
    /// another argument. Text that isn't a JSON object or list, such as a command, is left as it is.
    public static func arguments(_ text: String) -> String {
        guard let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
              (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil else { return text }
        var out = String.UnicodeScalarView()
        var indent = 0, leading = true, escaped = false
        for scalar in text.unicodeScalars {
            // In valid JSON a backslash is only ever inside a string.
            if escaped {
                escaped = false
                switch scalar {
                case "n":
                    out.append("\n")
                    out.append(contentsOf: String(repeating: " ", count: indent + 4).unicodeScalars)
                case "t": out.append("\t")
                default:
                    out.append("\\")
                    out.append(scalar)
                }
                continue
            }
            if scalar == "\\" { escaped = true; continue }
            if scalar == "\n" { indent = 0; leading = true } else if leading, scalar == " " { indent += 1 } else { leading = false }
            out.append(scalar)
        }
        return String(out)
    }

    private static func hidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return true
        default: break
        }
        // Fillers and the empty Braille cell draw as nothing.
        return scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800
    }

    /// The joiner and the style selector inside an emoji are left alone.
    private static func partOfEmoji(_ scalars: [Unicode.Scalar], _ i: Int) -> Bool {
        func emoji(_ j: Int) -> Bool {
            guard scalars.indices.contains(j) else { return false }
            let s = scalars[j]
            if s.value == 0xFE0F || (0x1F3FB...0x1F3FF).contains(s.value) { return emoji(j - 1) }
            return s.value > 0x2000 && s.properties.isEmoji
        }
        switch scalars[i].value {
        case 0x200D: return emoji(i - 1) && emoji(i + 1)
        case 0xFE0F: return i > 0 && scalars[i - 1].properties.isEmoji
        default: return false
        }
    }
}
