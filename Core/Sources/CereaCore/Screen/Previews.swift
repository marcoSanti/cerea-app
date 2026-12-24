import Foundation

/// A long text folded by lines and by characters, so one endless line cannot fill the screen.
public enum FoldedText {
    public static func preview(_ text: String, lines: Int = 14, characters: Int = 2000) -> String? {
        var seen = 0, count = 0
        var index = text.startIndex
        while index < text.endIndex {
            if text[index].isNewline {
                seen += 1
                if seen >= lines { return String(text[..<index]) }
            }
            count += 1
            if count > characters { return String(text[..<index]) }
            index = text.index(after: index)
        }
        return nil
    }
}

/// Time left, as "4:05" or "1:02:03"; "0:00" once it is over.
public enum Countdown {
    public static func clock(_ seconds: Double) -> String {
        let left = max(0, Int(seconds.rounded(.up)))
        let (h, m, s) = (left / 3600, left / 60 % 60, left % 60)
        let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
        return h > 0 ? "\(h):\(two(m)):\(two(s))" : "\(m):\(two(s))"
    }
}

/// What was dropped, pasted or picked: only files can be attached.
public enum Attachables {
    public struct Sorted: Equatable, Sendable {
        public var files: [URL] = []
        public var folders: [URL] = []
        public var links: [URL] = []
    }

    public static func sort(_ urls: [URL], isFolder: (URL) -> Bool) -> Sorted {
        var out = Sorted()
        for url in urls {
            if !url.isFileURL { out.links.append(url) }
            else if isFolder(url) { out.folders.append(url) }
            else { out.files.append(url) }
        }
        return out
    }
}
