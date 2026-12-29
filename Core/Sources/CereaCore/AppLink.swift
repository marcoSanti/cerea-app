// A `cerea://` link is the web address of the signed-in server with that scheme: it opens a chat, a
// project, a page or a session in the app. It only ever opens, fills in or picks the model of the
// chat not yet started: nothing is sent, started or changed, whoever wrote the link.
import Foundation

public enum AppLink: Equatable, Sendable {
    /// `leaf` is a message whose branch is to be shown.
    case chat(String, artifact: String?, leaf: String? = nil)
    case project(String)
    /// A new chat with this model, and `prompt` in the message field, unsent.
    case model(String, prompt: String? = nil)
    /// A Resources page, or one item of it.
    case resources(Section, item: String? = nil)
    /// One of the user's own models, to look at or change.
    case assistant(String)
    case session(computer: String, agent: String)
    /// A new chat with this text in the message field, unsent, and with this model when given.
    case newChat(prompt: String?, model: String? = nil)

    /// The Resources tabs, by the web's names.
    public enum Section: String, Sendable, CaseIterable {
        case models, memory
        case knowledge = "kb"
        case skills
        case connectors = "mcp"
        case agents

        /// Whether the tab has a view of one item.
        var hasItems: Bool { self == .models || self == .knowledge || self == .skills }
    }

    public static let scheme = "cerea"
    static let textLimit = 10_000

    public enum Problem: Error, Equatable, Sendable { case otherServer, unknown }

    public static func parse(_ url: URL, server: URL) -> Result<AppLink, Problem> {
        guard url.scheme?.lowercased() == scheme, url.user == nil, url.password == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty else { return .failure(.unknown) }
        let ownPort = server.port ?? (server.scheme == "http" ? 80 : 443)
        guard host.lowercased() == server.host?.lowercased(), (parts.port ?? ownPort) == ownPort else {
            return .failure(.otherServer)
        }
        var path = parts.percentEncodedPath.split(separator: "/").map(String.init)
        for segment in server.path.split(separator: "/").map(String.init) {
            guard path.first == segment else { return .failure(.otherServer) }
            path.removeFirst()
        }
        // As a web page reads its address: "+" is a space.
        var spaced = parts
        spaced.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        var query: [String: String] = [:]
        for item in spaced.queryItems ?? [] { query[item.name] = item.value }
        func plain(_ text: String?) -> String? {
            guard let text, !text.isEmpty, text.utf8.count <= 300, text != ".", text != "..",
                  !text.unicodeScalars.contains(where: { $0.value < 33 || $0 == "\\" }) else { return nil }
            return text
        }
        func id(_ text: String?) -> String? { plain(text?.removingPercentEncoding) }
        func words(_ text: String?) -> String? {
            let clean = String((text ?? "").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.value >= 32 }
                .map(Character.init).prefix(textLimit))
            return clean.isEmpty ? nil : clean
        }
        let prompt = words(query["prompt"] ?? query["q"])
        // The web takes the model from any address, and goes to the new chat with it.
        if let model = plain(query["model"]) { return .success(.newChat(prompt: prompt, model: model)) }
        let found: AppLink?
        switch path.first {
        case nil: found = .newChat(prompt: prompt)
        case "conversation" where path.count == 2:
            found = id(path[1]).map { .chat($0, artifact: words(query["artifact"]), leaf: plain(query["leafId"])) }
        case "projects" where path.count == 2: found = id(path[1]).map { .project($0) }
        case "models" where path.count >= 2:
            found = id(path.dropFirst().joined(separator: "/")).map { .model($0, prompt: prompt) }
        case "resources" where path.count == 1:
            found = resources(tab: query["tab"], item: plain(query["id"]), custom: plain(query["custom"]))
        case "code" where path.count == 1:
            if let computer = id(query["device"]), let agent = id(query["agent"]) {
                found = .session(computer: computer, agent: agent)
            } else {
                found = nil
            }
        default: found = nil
        }
        return found.map(Result.success) ?? .failure(.unknown)
    }

    /// Anything else than a tab's name lands on the models, and the tabs of old addresses on what
    /// took them in, as in the web interface.
    private static func resources(tab: String?, item: String?, custom: String?) -> AppLink {
        if tab == "local" { return .resources(.connectors) }
        if tab == "custom" { return item.map { .assistant($0) } ?? .resources(.models) }
        let section = tab.flatMap(Section.init(rawValue:)) ?? .models
        if section == .models, let custom { return .assistant(custom) }
        return .resources(section, item: section.hasItems ? item : nil)
    }

    /// The address of the same thing in the web interface, to hand to someone.
    public func webURL(server: URL) -> URL? {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        var base = parts.percentEncodedPath
        while base.hasSuffix("/") { base.removeLast() }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        var query: [URLQueryItem] = []
        switch self {
        case .chat(let id, let artifact, let leaf):
            parts.percentEncodedPath = base + "/conversation/" + escaped(id)
            if let artifact { query.append(URLQueryItem(name: "artifact", value: artifact)) }
            if let leaf { query.append(URLQueryItem(name: "leafId", value: leaf)) }
        case .project(let id): parts.percentEncodedPath = base + "/projects/" + escaped(id)
        case .model(let id, let prompt):
            parts.percentEncodedPath = base + "/models/" + id.split(separator: "/").map { escaped(String($0)) }.joined(separator: "/")
            if let prompt { query = [URLQueryItem(name: "prompt", value: prompt)] }
        case .resources(let section, let item):
            parts.percentEncodedPath = base + "/resources"
            query = [URLQueryItem(name: "tab", value: section.rawValue)]
            if let item { query.append(URLQueryItem(name: "id", value: item)) }
        case .assistant(let id):
            parts.percentEncodedPath = base + "/resources"
            query = [URLQueryItem(name: "tab", value: Section.models.rawValue), URLQueryItem(name: "custom", value: id)]
        case .session(let computer, let agent):
            parts.percentEncodedPath = base + "/code"
            query = [URLQueryItem(name: "device", value: computer), URLQueryItem(name: "agent", value: agent)]
        case .newChat(let prompt, let model):
            parts.percentEncodedPath = base + "/"
            if let model { query.append(URLQueryItem(name: "model", value: model)) }
            if let prompt { query.append(URLQueryItem(name: "prompt", value: prompt)) }
        }
        parts.queryItems = query.isEmpty ? nil : query
        // A web page reads "+" as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}
