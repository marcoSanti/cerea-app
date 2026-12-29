// A page with the files it names, as the web's pageBundle does: the stylesheets, scripts, pictures
// and fonts in the page's folder and below are put into the one document the sealed view draws,
// which reaches no network and no disk. The reader is the only way to a file, and nothing outside
// the page's folder, and nothing that holds secrets, is ever asked of it.
#if os(macOS) || os(Linux)
import Foundation

public enum PageBundler {
    public static let maxFiles = 64
    public static let maxBytes = 16 << 20
    /// The most the document may grow by.
    static let maxWritten = 24 << 20
    private static let maxDepth = 8

    public enum Reason: Equatable, Sendable { case external, outside, refused, limit }

    public struct NotLoaded: Equatable, Sendable {
        public var ref: String
        public var reason: Reason
    }

    public struct Result: Equatable, Sendable {
        public var html: String
        /// The files that were put in.
        public var sources: [String]
        public var notLoaded: [NotLoaded]
    }

    public enum ReadProblem: Error { case tooLarge }

    /// Reads one file, by its path below the session's folder, of at most `room` bytes.
    public typealias Reader = @Sendable (_ path: String, _ room: Int) async throws -> Data

    public enum Reference: Equatable {
        case ignore
        case external(String)
        case outside(String)
        case local(String)
    }

    /// Where a reference written in `file` points, if it stays below `root`.
    public static func resolve(_ raw: String, in file: String, root: String) -> Reference {
        let ref = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ref.isEmpty || ref.hasPrefix("#") { return .ignore }
        let lower = ref.lowercased()
        if ["data:", "blob:", "about:", "javascript:", "mailto:", "tel:"].contains(where: lower.hasPrefix) { return .ignore }
        let bare = String(ref.prefix { $0 != "?" && $0 != "#" })
        if ref.hasPrefix("/") || ref.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil {
            return .external(bare)
        }
        if ref.contains("\\") || ref.contains("\0") { return .outside(bare) }
        guard let decoded = bare.removingPercentEncoding, !decoded.isEmpty, !decoded.contains("\0"),
              !decoded.contains("\\") else { return .outside(bare) }
        var stack = directory(file).split(separator: "/").map(String.init)
        for part in decoded.split(separator: "/") where part != "." {
            if part == ".." {
                if stack.popLast() == nil { return .outside(bare) }
            } else {
                stack.append(String(part))
            }
        }
        let above = root.split(separator: "/").map(String.init)
        guard stack.count > above.count, Array(stack.prefix(above.count)) == above else { return .outside(bare) }
        return .local(stack.joined(separator: "/"))
    }

    /// Names that hold secrets: never asked for, whatever the page says. The computer's own deny
    /// list is the authority.
    public static func isSecret(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        let name = parts.last ?? ""
        if name == ".envrc" || name == ".env" { return true }
        if name.hasPrefix(".env."), ![".example", ".sample", ".template"].contains(where: name.hasSuffix) { return true }
        if [".pem", ".key", ".p12", ".pfx", ".kdbx", ".tfstate"].contains(where: name.hasSuffix) { return true }
        if ["id_rsa", "id_ecdsa", "id_ed25519"].contains(where: name.hasPrefix) { return true }
        if name.hasPrefix("secrets.y"), name.hasSuffix("ml") { return true }
        if [".netrc", ".npmrc", ".pypirc", ".git-credentials"].contains(name) { return true }
        let tail = parts.suffix(2).joined(separator: "/")
        if tail == ".aws/credentials" || tail == ".docker/config.json" { return true }
        return parts.contains(".ssh") || parts.contains(".gnupg")
    }

    static func directory(_ path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    public static func bundle(_ html: String, path: String, read: @escaping Reader) async -> Result {
        var work = Work(page: path, read: read)
        let out = await work.document(html)
        return Result(html: out, sources: work.sources, notLoaded: work.notLoaded)
    }

    private enum Context { case script, style, other }

    private struct Work {
        let page: String
        let root: String
        let read: Reader
        var sources: [String] = []
        var notLoaded: [NotLoaded] = []
        private var cache: [String: Data?] = [:]
        private var bytes = 0
        private var written = 0
        private var attempts = 0
        private let deadline = Date().addingTimeInterval(15)

        init(page: String, read: @escaping Reader) {
            self.page = page
            root = PageBundler.directory(page)
            self.read = read
        }

        mutating func skip(_ ref: String, _ reason: Reason) {
            if !notLoaded.contains(where: { $0.ref == ref }) { notLoaded.append(NotLoaded(ref: ref, reason: reason)) }
        }

        /// The bytes a reference names, with their path; nil, and noted, when they are not put in.
        mutating func fetch(_ raw: String, from file: String, _ context: Context) async -> (Data, String)? {
            switch PageBundler.resolve(raw, in: file, root: root) {
            case .ignore: return nil
            case .external(let ref):
                // What the sealed view lets through still loads there.
                let hosts = context == .script ? SealedPolicy.scriptHosts : context == .style ? SealedPolicy.styleHosts : []
                if !hosts.contains(where: { ref == $0 || ref.hasPrefix($0 + "/") }) { skip(ref, .external) }
                return nil
            case .outside(let ref):
                skip(ref, .outside)
                return nil
            case .local(let path):
                if PageBundler.isSecret(path) { skip(path, .refused); return nil }
                if let kept = cache[path] { return kept.flatMap { take($0, path) } }
                guard sources.count < PageBundler.maxFiles, attempts < 2 * PageBundler.maxFiles, Date() < deadline else {
                    skip(path, .limit)
                    return nil
                }
                attempts += 1
                let room = PageBundler.maxBytes - bytes
                do {
                    let data = try await read(path, room)
                    guard data.count <= room else { skip(path, .limit); return nil }
                    bytes += data.count
                    sources.append(path)
                    cache[path] = data
                    return take(data, path)
                } catch ReadProblem.tooLarge {
                    skip(path, .limit)
                } catch {
                    skip(path, .refused)
                }
                cache[path] = Data?.none
                return nil
            }
        }

        private mutating func take(_ data: Data, _ path: String) -> (Data, String)? {
            guard written + data.count <= PageBundler.maxWritten else { skip(path, .limit); return nil }
            written += data.count
            return (data, path)
        }

        mutating func dataURL(_ raw: String, from file: String) async -> String? {
            guard let (data, path) = await fetch(raw, from: file, .other) else { return nil }
            return "data:\(Self.mime(path));base64,\(data.base64EncodedString())"
        }

        static func mime(_ path: String) -> String {
            let known = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                         "webp": "image/webp", "avif": "image/avif", "bmp": "image/bmp", "ico": "image/x-icon",
                         "svg": "image/svg+xml", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf",
                         "otf": "font/otf", "mp4": "video/mp4", "webm": "video/webm", "mp3": "audio/mpeg",
                         "wav": "audio/wav", "ogg": "audio/ogg", "m4a": "audio/mp4", "vtt": "text/vtt",
                         "json": "application/json", "wasm": "application/wasm"]
            return known[PresentedFile.ending(path)] ?? "application/octet-stream"
        }

        /// `url()` and `@import` of a stylesheet that lies at `file`.
        mutating func css(_ text: String, at file: String, chain: Set<String>) async -> String {
            let pattern = #"/\*[\s\S]*?(?:\*/|$)|@import\s+(?:url\(\s*)?(?:"([^"\n]*)"|'([^'\n]*)'|([^"'\s;)]+))\s*\)?([^;{}]*);|url\(\s*(?:"([^"\n]*)"|'([^'\n]*)'|([^)"'\s][^)\n]*?))\s*\)"#
            return await replacing(pattern, in: text) { work, groups in
                if let ref = groups[1] ?? groups[2] ?? groups[3] {
                    let media = (groups[4] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if case .local(let path) = PageBundler.resolve(ref, in: file, root: work.root), chain.contains(path) {
                        return ""
                    }
                    guard chain.count < PageBundler.maxDepth,
                          let (data, path) = await work.fetch(ref, from: file, .style) else { return nil }
                    let inner = await work.css(String(decoding: data, as: UTF8.self), at: path, chain: chain.union([file]))
                    return media.isEmpty || media.hasPrefix("layer") || media.hasPrefix("supports")
                        ? inner : "@media \(media) {\n\(inner)\n}"
                }
                if let ref = groups[5] ?? groups[6] ?? groups[7] {
                    return await work.dataURL(ref, from: file).map { "url(\"\($0)\")" }
                }
                return nil
            }
        }

        /// Every match of `pattern` replaced by what `with` answers; nil leaves it as it was.
        private mutating func replacing(_ pattern: String, in text: String,
                                        with: (inout Work, [String?]) async -> String?) async -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
            let all = text as NSString
            var out = "", done = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: all.length)) {
                let groups = (0..<match.numberOfRanges).map { index -> String? in
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? nil : all.substring(with: range)
                }
                guard let new = await with(&self, groups) else { continue }
                out += all.substring(with: NSRange(location: done, length: match.range.location - done)) + new
                done = match.range.location + match.range.length
            }
            return out + all.substring(from: done)
        }

        /// Comments and the inside of scripts and styles are told apart from tags, so that text is
        /// never taken for a reference.
        mutating func document(_ html: String) async -> String {
            let pattern = #"<!--[\s\S]*?(?:-->|$)|<(script|style)\b((?:"[^"]*"|'[^']*'|[^'">])*)>([\s\S]*?)(?:</\1\s*>|$)|<(link|img|source|video|audio|image|input|use|div|span|p|a|body|section|table|td|header|main|footer|figure|li|ul|h[1-6])\b((?:"[^"]*"|'[^']*'|[^'">])*)>"#
            return await replacing(pattern, in: html) { work, groups in
                if let name = groups[1]?.lowercased() {
                    let attributes = groups[2] ?? "", body = groups[3] ?? ""
                    if name == "style" {
                        let new = await work.css(body, at: work.page, chain: [])
                        return new == body ? nil : "<style\(attributes)>\(Self.closing(new, "style"))</style>"
                    }
                    guard let source = Self.attribute("src", in: attributes),
                          let (data, _) = await work.fetch(source.value, from: work.page, .script) else { return nil }
                    var kept = (attributes as NSString).replacingCharacters(in: source.range, with: "")
                    // Deferred and module scripts run after the page is read; an inline one with
                    // this type does too.
                    if Self.attribute("type", in: kept) == nil,
                       kept.range(of: #"(^|\s)defer(\s|=|$)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                        kept += " type=\"module\""
                    }
                    return "<script\(kept)>\(Self.closing(String(decoding: data, as: UTF8.self), "script"))</script>"
                }
                guard let tag = groups[4]?.lowercased() else { return nil }
                var attributes = groups[5] ?? ""
                if tag == "link" {
                    let rel = (Self.attribute("rel", in: attributes)?.value ?? "").lowercased().split(separator: " ")
                    if rel.contains("stylesheet"), !rel.contains("alternate"),
                       let href = Self.attribute("href", in: attributes),
                       let (data, path) = await work.fetch(href.value, from: work.page, .style) {
                        let sheet = await work.css(String(decoding: data, as: UTF8.self), at: path, chain: [])
                        let media = Self.attribute("media", in: attributes).map { " media=\"\(Self.escaped($0.value))\"" } ?? ""
                        return "<style\(media)>\(Self.closing(sheet, "style"))</style>"
                    }
                    return nil
                }
                var changed = false
                var names: [String] = []
                switch tag {
                case "img", "source": names = ["src", "srcset"]
                case "video": names = ["src", "poster"]
                case "audio", "input": names = ["src"]
                case "image": names = ["href", "xlink:href"]
                default: break
                }
                for name in names {
                    guard let found = Self.attribute(name, in: attributes) else { continue }
                    var value: String?
                    if name == "srcset" {
                        var parts: [String] = [], any = false
                        for candidate in found.value.split(separator: ",") {
                            var words = candidate.split(whereSeparator: \.isWhitespace).map(String.init)
                            guard !words.isEmpty else { continue }
                            if let url = await work.dataURL(words[0], from: work.page) { words[0] = url; any = true }
                            parts.append(words.joined(separator: " "))
                        }
                        if any { value = parts.joined(separator: ", ") }
                    } else {
                        value = await work.dataURL(found.value, from: work.page)
                    }
                    if let value {
                        attributes = (attributes as NSString)
                            .replacingCharacters(in: found.range, with: " \(name)=\"\(Self.escaped(value))\"")
                        changed = true
                    }
                }
                if let style = Self.attribute("style", in: attributes) {
                    let new = await work.css(style.value, at: work.page, chain: [])
                    if new != style.value {
                        attributes = (attributes as NSString)
                            .replacingCharacters(in: style.range, with: " style=\"\(Self.escaped(new))\"")
                        changed = true
                    }
                }
                return changed ? "<\(groups[4] ?? tag)\(attributes)>" : nil
            }
        }

        /// An attribute of a tag, with the range of all of it, the space before it included.
        static func attribute(_ name: String, in attributes: String) -> (value: String, range: NSRange)? {
            let pattern = #"(?:^|\s+)([^\s"'>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let all = attributes as NSString
            for match in regex.matches(in: attributes, range: NSRange(location: 0, length: all.length)) {
                guard all.substring(with: match.range(at: 1)).lowercased() == name else { continue }
                for group in 2...4 where match.range(at: group).location != NSNotFound {
                    let value = all.substring(with: match.range(at: group))
                        .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                        .replacingOccurrences(of: "&amp;", with: "&")
                    return (value, match.range)
                }
                return nil
            }
            return nil
        }

        static func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        }

        /// Text put into a script or style must not end it.
        static func closing(_ text: String, _ tag: String) -> String {
            text.replacingOccurrences(of: "</" + tag, with: "<\\/" + tag, options: .caseInsensitive)
        }
    }
}
#endif
