import Foundation

/// Where this app keeps everything galopin touches. It is never galopin's own default directory,
/// so a pairing made by the CLI or by the Electron app is left alone.
public struct GalopinHome: Equatable, Sendable {
    /// The app's own data directory (0700).
    public var support: String

    /// The pairing's directory when it is not `<support>/galopin`.
    private var other: String?
    /// The user chose to use a pairing another app made: its directory is used where it is.
    public private(set) var takenOver = false

    public init(support: String) { self.support = support }

    /// Another directory of this app's own (a second account or server).
    public init(support: String, directory: String) { self.support = support; other = directory }

    /// Only after the user chose to take the pairing over: the one way to the default directory.
    public init(support: String, takingOver directory: String) {
        self.support = support; other = directory; takenOver = true
    }

    public var galopinDirectory: String { other ?? support + "/galopin" }
    public var credentialsFile: String { galopinDirectory + "/credentials.json" }
    public var mcpFile: String { galopinDirectory + "/mcp.json" }
    public var shimDirectory: String { support + "/shims" }
    public var npmCache: String { support + "/npm-cache" }

    /// What Go's os.UserConfigDir gives galopin: the directory this app must never use.
    public static func defaultGalopinDirectory(home: String, environment: [String: String], isMac: Bool) -> String {
        if isMac { return home + "/Library/Application Support/galopin" }
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        return base + "/galopin"
    }

    public struct UsesDefaultDirectory: Error, CustomStringConvertible {
        public var description: String { "Refusing to use the directory another installation keeps its pairing in." }
    }

    /// Makes the directories, after checking that none of them is, or is inside, the default one
    /// (symbolic links resolved).
    public func prepare(home: String, environment: [String: String], isMac: Bool) throws {
        let reserved = Self.resolve(Self.defaultGalopinDirectory(home: home, environment: environment, isMac: isMac))
        for path in takenOver ? [support] : [support, galopinDirectory] {
            let p = Self.resolve(path)
            // Compared without case: a Mac's file system ignores it.
            let (a, b) = (p.lowercased(), reserved.lowercased())
            if a == b || a.hasPrefix(b + "/") { throw UsesDefaultDirectory() }
        }
        try StableCopy.ensurePrivateDirectory(support)
        // Another app's directory is left as it is.
        if !takenOver { try StableCopy.ensurePrivateDirectory(galopinDirectory) }
    }

    static func resolve(_ path: String) -> String {
        var head = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        while head != "/", !FileManager.default.fileExists(atPath: head) {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        head = URL(fileURLWithPath: head).resolvingSymlinksInPath().path
        return tail.reduce(head) { ($0 as NSString).appendingPathComponent($1) }
    }

    /// The environment of every galopin the app runs: the app's own without anything that would
    /// redirect galopin, its own Node first on PATH, and the marks that say a desktop app runs it.
    public func environment(base: [String: String], nodeBinDirectory: String?) -> [String: String] {
        var env = base.filter { !$0.key.hasPrefix("GALOPIN_") }
        env["CEREA_DESKTOP_APP"] = "1"
        env["GALOPIN_INSTALL_DIR"] = shimDirectory
        env["npm_config_cache"] = npmCache
        env["npm_config_update_notifier"] = "false"
        let path = env["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if let node = nodeBinDirectory {
            // GALOPIN_NODE_DIR lets galopin find the app's node for a connector it starts.
            env["PATH"] = node + ":" + path
            env["GALOPIN_NODE_DIR"] = node
        } else {
            env["PATH"] = path
        }
        return env
    }
}
