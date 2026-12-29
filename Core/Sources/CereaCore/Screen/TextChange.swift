import Foundation

/// What became of a text: the one part that differs, between what begins and ends both. Places are
/// UTF-16 offsets, as a text view counts them.
public struct TextChange: Equatable, Sendable {
    /// Where the changed part begins, in the old text.
    public var location: Int
    /// How much of the old text it replaces.
    public var length: Int
    public var replacement: String

    public var range: NSRange { NSRange(location: location, length: length) }

    public init(from old: String, to new: String) {
        let a = Array(old.utf16), b = Array(new.utf16)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        // Not between the two halves of a character.
        if start > 0, UTF16.isLeadSurrogate(a[start - 1]) { start -= 1 }
        var end = 0
        while end < a.count - start, end < b.count - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(a[a.count - end]) { end -= 1 }
        location = start
        length = a.count - start - end
        replacement = String(decoding: b[start..<(b.count - end)], as: UTF16.self)
    }

    /// The selection of the old text in the new one. What stands before the change stays, what stands
    /// after it moves with its text. A caret at words added at the end stays before them, unless the
    /// field was empty.
    public func moved(_ selection: NSRange, in old: String) -> NSRange {
        let count = old.utf16.count, added = replacement.utf16.count
        func place(_ offset: Int) -> Int {
            if offset < location { return offset }
            if offset >= location + length {
                if length == 0, offset == location, location == count, count > 0 { return offset }
                return offset + added - length
            }
            return location + added
        }
        let start = place(selection.location)
        let end = selection.length == 0 ? start : place(selection.location + selection.length)
        return NSRange(location: start, length: max(0, end - start))
    }

    public func applied(to text: String) -> String {
        let units = Array(text.utf16)
        let from = min(location, units.count), to = min(location + length, units.count)
        return String(decoding: units[..<from], as: UTF16.self) + replacement
            + String(decoding: units[to...], as: UTF16.self)
    }

    /// `base` was changed twice: by the typist, to `typed`, and from outside, to `other`. Both
    /// changes in one text; nothing of either is left out.
    public static func merged(base: String, typed: String, other: String) -> String {
        if typed == base { return other }
        if other == base { return typed }
        let mine = TextChange(from: base, to: typed)
        var theirs = TextChange(from: base, to: other)
        // Into an empty field the words from outside come first, on their own lines.
        if base.allSatisfy(\.isWhitespace), !other.isEmpty { return other + "\n\n" + typed }
        // Both added at the end: the typing belongs to the text before.
        let appended = theirs.length == 0 && theirs.location == base.utf16.count && mine.location == theirs.location
        if !appended, theirs.location + theirs.length <= mine.location {
            // Before what was typed: it goes in first, and the typing moves along.
            var shifted = mine
            shifted.location += theirs.replacement.utf16.count - theirs.length
            return shifted.applied(to: theirs.applied(to: base))
        }
        if theirs.location >= mine.location + mine.length {
            theirs.location += mine.replacement.utf16.count - mine.length
            return theirs.applied(to: mine.applied(to: base))
        }
        // Both changed the same place: what came from outside follows.
        return theirs.replacement.isEmpty ? typed : typed + "\n\n" + theirs.replacement
    }
}
