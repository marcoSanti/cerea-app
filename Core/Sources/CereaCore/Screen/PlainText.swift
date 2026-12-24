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
