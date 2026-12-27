import Foundation

/// The commands that add a computer for coding agents, as the web interface's "Pair a computer"
/// prints them: install, enroll with the chosen options, run. A default adds no flag.
public struct AgentEnrollment: Equatable, Sendable {
    public enum Engine: String, CaseIterable, Sendable { case opencode, goose, vibe }
    public static let defaultTerminals = 8
    /// The installer puts it here; a fresh computer does not have that folder on its PATH yet.
    static let program = "~/.local/bin/galopin"

    /// goose has no providers of its own: what was ticked for them is not kept out of sight.
    public var engine = Engine.opencode {
        didSet { if engine == .goose { (allowOpencodeProvider, noVibeSearch) = (false, false) } }
    }
    public var installOpencode = false
    public var billToDefault = true
    public var allowTerminal = true
    public var maxTerminals = AgentEnrollment.defaultTerminals
    public var allowProjectConfig = false
    public var allowCommandShell = true
    public var allowBackgroundSubagents = true
    public var noAgentTools = false
    public var allowOpencodeProvider = false
    /// Only for Vibe with its own providers: without them it has no web search.
    public var noVibeSearch = false
    /// One folder a line.
    public var workspaceRoots = ""
    public var noFiles = false
    public var allowFileWrite = true
    /// One pattern a line.
    public var fileDeny = ""
    public var noDefaultFileDeny = false

    public init() {}

    public static let keepRunning = program + " service install"
    public static let stopKeeping = program + " service uninstall"
    public static let linger = "loginctl enable-linger \"$USER\""
    public static let macLog = "~/Library/Logs/galopin.log"

    /// What can be downloaded by hand, from the server itself.
    public static let downloads = ["galopin-linux-amd64", "galopin-linux-arm64", "galopin-darwin-arm64",
                                   "galopin-darwin-amd64", "SHA256SUMS"]

    public static func download(_ name: String, server: String) -> String { trimmed(server) + "/galopin/" + name }

    /// For a shell: whatever is typed reaches `enroll` as one argument.
    public static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private static func trimmed(_ server: String) -> String {
        var out = server
        while out.hasSuffix("/") { out.removeLast() }
        return out
    }

    private static func listed(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Whether `--allow-opencode-provider` applies: goose has no providers of its own, and `enroll`
    /// refuses the flag together with a project's own setup.
    public var keepsOwnProviders: Bool { engine != .goose && allowOpencodeProvider && !allowProjectConfig }

    private var vibeSearchDisabled: Bool { engine == .vibe && keepsOwnProviders && noVibeSearch }

    /// Each flag with its value, one to a line of the command.
    public var flags: [String] {
        var out: [String] = []
        if engine != .opencode { out.append("--engine \(engine.rawValue)") }
        if billToDefault { out.append("--default-group") }
        if !allowTerminal { out.append("--no-terminal") }
        else if maxTerminals >= 1, maxTerminals != Self.defaultTerminals { out.append("--max-terminals \(maxTerminals)") }
        if allowProjectConfig { out.append("--allow-project-config") }
        if !allowCommandShell { out.append("--no-command-shell") }
        if !allowBackgroundSubagents { out.append("--no-background-subagents") }
        if noAgentTools { out.append("--no-agent-tools") }
        if keepsOwnProviders { out.append("--allow-opencode-provider") }
        if vibeSearchDisabled { out.append("--no-vibe-search") }
        out += Self.listed(workspaceRoots).map { "--workspace-root " + Self.quoted($0) }
        if noFiles { out.append("--no-files") }
        else if !allowFileWrite { out.append("--no-file-write") }
        out += Self.listed(fileDeny).map { "--file-deny " + Self.quoted($0) }
        if noDefaultFileDeny { out.append("--no-default-file-deny") }
        return out
    }

    /// One step a line; a failed step never runs the next one.
    public func command(server: String) -> String {
        let server = Self.trimmed(server)
        var install = "curl -fsSL " + Self.quoted(server + "/galopin/install.sh") + " | sh"
        if engine != .opencode { install += " -s -- --engine \(engine.rawValue)" }
        else if installOpencode { install += " -s -- --with-opencode" }
        let enroll = ([Self.program + " enroll", "--cerea " + Self.quoted(server)] + flags)
            .joined(separator: " \\\n  ")
        return [install, enroll, Self.program + " run"].joined(separator: " &&\n")
    }

    /// How many of the options under "Advanced" differ from where they start.
    public var advancedChanged: Int {
        [engine != .opencode, !allowTerminal || maxTerminals != Self.defaultTerminals, !allowCommandShell,
         !allowBackgroundSubagents, noAgentTools, keepsOwnProviders,
         vibeSearchDisabled, !Self.listed(workspaceRoots).isEmpty, noFiles, !allowFileWrite && !noFiles,
         !Self.listed(fileDeny).isEmpty, noDefaultFileDeny, !billToDefault].filter { $0 }.count
    }
}
