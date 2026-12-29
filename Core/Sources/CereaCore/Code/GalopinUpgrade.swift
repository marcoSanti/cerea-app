import Foundation

/// Upgrading galopin on a paired computer, as the web interface's `DeviceUpgrade` has it. The
/// server says how it is done there; only `button` is done from here.
public struct GalopinInfo: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public enum State: Equatable, Sendable { case running, done, failed }
        public var state: State
        public var target: String
        public init(state: State, target: String) { self.state = state; self.target = target }
    }

    public var version: String?
    /// It is older than this server asks for.
    public var outdated: Bool
    /// The server would start an upgrade now.
    public var possible: Bool
    public var how: String?
    /// The one started from Cerea, while the server shows it.
    public var run: Run?

    public init(version: String?, outdated: Bool, possible: Bool = false, how: String? = nil, run: Run? = nil) {
        self.version = version; self.outdated = outdated; self.possible = possible; self.how = how; self.run = run
    }
}

/// What to offer for an outdated galopin.
public enum UpgradeAdvice: Equatable, Sendable {
    case button
    /// The galopin inside this app, on this Mac.
    case comesWithThisApp
    /// Run by the Cerea app on another computer.
    case desktopApp
    case retiredConnector
    case docker
    case launchd
    case foreground
    case command
}

public enum GalopinUpgrade {
    public static let releases = URL(string: "https://github.com/paoloviviani/Cerea/releases")!
    public static let image = "ghcr.io/paoloviviani/galopin"
    /// Where the installer's log of an upgrade is, on the computer.
    public static let logHint = "~/.config/galopin/backups/upgrade-<date>.log"

    /// Nil: there is nothing to offer, as it is not outdated or one is running.
    public static func advice(_ info: GalopinInfo, thisMac: Bool) -> UpgradeAdvice? {
        guard info.outdated, info.run?.state != .running else { return nil }
        if thisMac { return .comesWithThisApp }
        switch info.how {
        case "button": return info.possible ? .button : .command
        case "desktop_app": return .desktopApp
        case "mac_app": return .retiredConnector
        case "docker": return .docker
        case "launchd": return .launchd
        case "foreground": return .foreground
        default: return .command
        }
    }

    /// Keeps the pairing and the settings.
    public static func command(server: URL) -> String {
        var address = server.absoluteString
        while address.hasSuffix("/") { address.removeLast() }
        return "curl -fsSL \(quoted(address + "/galopin/install.sh")) | sh -s -- --upgrade"
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Nil where the server's version is not known or is no version.
    public static func dockerPull(version: String?) -> String? {
        guard let version, version.range(of: #"^[0-9][0-9A-Za-z._-]*$"#, options: .regularExpression) != nil else { return nil }
        return "docker pull \(image):\(version)"
    }
}
