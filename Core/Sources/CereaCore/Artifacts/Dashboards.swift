import Foundation

/// A training run's live dashboard, a Space on Hugging Face, as its tool printed it. As the web's
/// `trackio.ts`: read from tool output only, never from what the model wrote, and only `*.hf.space`.
public struct Dashboard: Equatable, Sendable, Identifiable {
    public var url: URL
    /// `owner/name` where the source says it, else the Space's host name.
    public var label: String
    public var id: String { url.absoluteString }

    private static let tools = #"^(hf_(jobs|sandbox)(_|$)|create_trackio$)"#

    /// The dashboards of one reply's tool results, first seen first.
    public static func of(_ message: Message) -> [Dashboard] {
        guard message.role.known == .assistant else { return [] }
        var found: [Dashboard] = []
        for update in message.updates {
            guard let result = update.tool?.result, result.status == "success", let name = result.call?.name ?? update.tool?.call?.name,
                  name.range(of: tools, options: .regularExpression) != nil else { continue }
            for case .object(let output) in result.outputs ?? [] {
                guard case .string(let text)? = output["text"] else { continue }
                for dashboard in extract(text) where !found.contains(where: { $0.id == dashboard.id }) {
                    found.append(dashboard)
                }
            }
        }
        return found
    }

    /// The address and the word Trackio have to stand on one line.
    public static func extract(_ text: String) -> [Dashboard] {
        guard text.range(of: "trackio", options: .caseInsensitive) != nil,
              let spaces = try? NSRegularExpression(pattern: #"https?://([a-z0-9][a-z0-9-]*)\.hf\.space(?![a-z0-9@-]|\.[a-z0-9])(/[^\s"'<>)\]}]*)?"#,
                                                    options: .caseInsensitive),
              let pages = try? NSRegularExpression(pattern: #"https?://huggingface\.co/spaces/([A-Za-z0-9][\w.-]*)/([\w.-]+)"#)
        else { return [] }
        var found: [Dashboard] = []
        func add(_ address: String, _ label: String) {
            guard let url = URL(string: address), url.user == nil, url.password == nil,
                  !found.contains(where: { $0.url == url }) else { return }
            found.append(Dashboard(url: url, label: label))
        }
        let trailing = CharacterSet(charactersIn: ".,;:!?'\"\u{201C}\u{201D}\u{2019})]}")
        for line in text.split(whereSeparator: \.isNewline).map(String.init)
        where line.range(of: "trackio", options: .caseInsensitive) != nil {
            let all = NSRange(line.startIndex..., in: line)
            func group(_ match: NSTextCheckingResult, _ i: Int) -> String {
                Range(match.range(at: i), in: line).map { String(line[$0]) } ?? ""
            }
            for match in spaces.matches(in: line, range: all) {
                let subdomain = group(match, 1).lowercased()
                let raw = group(match, 0).trimmingCharacters(in: trailing)
                // Read again as an address: what is opened must be that host.
                guard let parts = URLComponents(string: raw), parts.host?.lowercased() == subdomain + ".hf.space",
                      parts.user == nil, parts.password == nil else { continue }
                let path = parts.percentEncodedPath == "/" ? "" : parts.percentEncodedPath
                let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
                add("https://\(subdomain).hf.space\(path)\(query)", subdomain)
            }
            for match in pages.matches(in: line, range: all) {
                let owner = group(match, 1), name = group(match, 2).trimmingCharacters(in: trailing)
                let subdomain = "\(owner)-\(name)".lowercased()
                    .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                guard !name.isEmpty, !subdomain.isEmpty else { continue }
                add("https://\(subdomain).hf.space", "\(owner)/\(name)")
            }
        }
        return found
    }
}
