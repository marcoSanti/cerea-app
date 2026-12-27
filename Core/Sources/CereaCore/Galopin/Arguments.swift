import Foundation

/// What the app asks galopin to do, as argument lists. Never a shell string.
/// Port of Cerea's desktop/src/main/galopinArgs.ts.
public enum GalopinArguments {
    public enum Flow: String, Sendable { case auto, device, loopback }

    public struct PairOptions: Equatable, Sendable {
        /// A coding-agent computer; false enrols connectors-only.
        public var agent: Bool
        public var flow: Flow
        public var engine: String?
        public var group: String?
        public var defaultGroup: Bool
        public var noTerminal: Bool
        public var noFiles: Bool
        public var allowProjectConfig: Bool
        public var workspaceRoots: [String]
        public var safeDirs: [String]
        /// `--allow-terminal`: turns terminals on again where they were off before.
        public var allowTerminal = false
        /// Refuses slash commands whose template runs shell.
        public var noCommandShell = false
        /// `--allow-command-shell`: allows them again where they were refused before.
        public var allowCommandShell = false
        /// Saving files in the file browser; nil keeps what galopin has.
        public var saveFiles: Bool?
        /// The engine's own providers (opencode, Vibe). Not with `allowProjectConfig`, which wins.
        public var allowEngineProviders = false
        public var allowFreeModels = false
        /// `--no-vibe-search`. galopin keeps it from an earlier enrolment when the flag is left out.
        public var noVibeSearch = false

        public init(agent: Bool, flow: Flow = .auto, engine: String? = nil, group: String? = nil, defaultGroup: Bool = false,
                    noTerminal: Bool = false, noFiles: Bool = false, allowProjectConfig: Bool = false,
                    workspaceRoots: [String] = [], safeDirs: [String] = []) {
            self.agent = agent; self.flow = flow; self.engine = engine; self.group = group; self.defaultGroup = defaultGroup
            self.noTerminal = noTerminal; self.noFiles = noFiles; self.allowProjectConfig = allowProjectConfig
            self.workspaceRoots = workspaceRoots; self.safeDirs = safeDirs
        }
    }

    /// `replace` is a fresh enrolment over a pairing that exists (adding coding agents to a
    /// connectors-only computer): galopin then asks before overwriting, and nobody is there to
    /// answer, so `--yes` says it.
    ///
    /// `issuer` and `clientID` are what the app read from the server's enroll.json. With them
    /// galopin does not read it itself, and so never asks (on a closed stdin) whether to sign in on
    /// another domain. A connectors-only computer has no gateway.
    public static func enroll(address: String, options o: PairOptions, replace: Bool = false, home: String,
                              issuer: String? = nil, clientID: String? = nil, gateway: String? = nil) -> [String] {
        var a = ["enroll", "--cerea", address]
        if let issuer, !issuer.isEmpty { a += ["--issuer", issuer] }
        if let clientID, !clientID.isEmpty { a += ["--client-id", clientID] }
        if o.agent, let gateway, !gateway.isEmpty { a += ["--gateway", gateway] }
        if replace { a.append("--yes") }
        if !o.agent { a.append("--connectors-only") }
        if o.flow == .device { a.append("--device") }
        if o.flow == .loopback { a.append("--loopback") }
        if o.agent {
            if let engine = o.engine, !engine.isEmpty { a += ["--engine", engine] }
            if o.defaultGroup { a.append("--default-group") } else if let g = o.group, !g.isEmpty { a += ["--group", g] }
            if o.noTerminal { a.append("--no-terminal") }
            if o.noFiles { a.append("--no-files") }
            if o.allowTerminal && !o.noTerminal { a.append("--allow-terminal") }
            if o.noCommandShell { a.append("--no-command-shell") }
            if o.allowCommandShell && !o.noCommandShell { a.append("--allow-command-shell") }
            if let save = o.saveFiles { a.append(save ? "--allow-file-write" : "--no-file-write") }
            // galopin refuses the two together.
            if o.allowProjectConfig { a.append("--allow-project-config") }
            else if o.allowEngineProviders { a.append("--allow-opencode-provider") }
            if o.allowFreeModels { a.append("--allow-free-models") }
            if o.noVibeSearch { a.append("--no-vibe-search") }
            for r in o.workspaceRoots { a += ["--workspace-root", expandHome(r, home: home)] }
            for d in o.safeDirs { a += ["--safe-dir", expandHome(d, home: home)] }
        }
        return a
    }

    static func expandHome(_ path: String, home: String) -> String {
        path.hasPrefix("~/") ? home + "/" + path.dropFirst(2) : path
    }

    /// Points a command at this app's own galopin directory. `creds` is that directory's
    /// credentials.json (mcp.json and everything else lives beside it).
    public static func withCredentials(_ args: [String], _ creds: String?) -> [String] {
        guard let creds, let cmd = args.first else { return args }
        let sub = args.count > 1 ? args[1] : ""
        if cmd == "service" {
            if sub != "install" { return args }
            guard let at = args.firstIndex(of: "--") else { return args + ["--", "--creds", creds] }
            return Array(args[...at]) + ["--creds", creds] + Array(args[(at + 1)...])
        }
        if cmd == "setup" && !args.contains("--desktop") { return args }
        // These say nothing about a pairing and take no --creds.
        if ["version", "--version", "licenses", "engine"].contains(cmd) { return args }
        let at = ["browser", "launch", "setup", "auth", "files", "connectors"].contains(cmd) ? 2 : 1
        var out = args
        // `connectors test NAME` reads the name before the flags.
        let position = cmd == "connectors" && args.count > 2 && !args[2].hasPrefix("-") ? 3 : min(at, args.count)
        out.insert(contentsOf: ["--creds", creds], at: position)
        return out
    }

    public static func engineInstall(_ engine: String) -> [String] { ["engine", "install", engine] }

    /// The engines `galopin engine install` knows.
    public static let ownEngines = ["goose", "vibe"]
}
