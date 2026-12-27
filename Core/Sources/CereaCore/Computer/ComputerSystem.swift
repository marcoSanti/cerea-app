#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Everything `ComputerEngine` takes from outside.
public struct ComputerEnvironment: Sendable {
    /// galopin and the Node tree inside the app; nil in a development build.
    public var bundledGalopin: String?
    public var bundledNode: String?
    /// The app's own data directory.
    public var supportDirectory: String
    public var homeDirectory: String
    public var processEnvironment: [String: String]
    public var isMac: Bool
    public var openBrowser: @MainActor @Sendable (URL) -> Void
    public var pacing: Pacing = .real
    public var supervision = GalopinSupervisor.Timing()
    /// Blocks: asks the server who it is.
    public var findServer: @Sendable (String) -> Pairing.Server? = { ServerProbe.find($0) }
    /// Blocks: who the credentials in that file are signed in as; nil when it can't be told.
    var signedInEmail: @Sendable (String) -> String? = { SignedInAccount.email(credentialsFile: $0) }
    /// Blocks: whether Vibe's Mistral sign-in is in the keychain, asking for no secret and showing
    /// no dialog. Nil: this system can't tell.
    public var mistralSignIn: (@Sendable () -> MistralSignIn)?
    /// Blocks: the processes of this computer.
    public var processes: @Sendable () -> [ProcessScan.Row] = { ComputerEnvironment.ps() }
    /// How long a sign-in to a connector is waited for.
    public var connectorSignInLimit: TimeInterval = 300
    /// What this app runs from: a galopin whose parent runs it is not an orphan.
    public var appExecutable = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
    /// After another galopin was stopped, how long it is given to come back.
    public var settle: TimeInterval = 3
    /// Where programs are installed that an app opened from the Finder does not have on its PATH.
    /// galopin looks in the same places (addToolDirsToPath).
    public var toolDirectories: [String] = []
    /// Opens a script in the terminal app. Nil: this system can't.
    public var openTerminal: (@MainActor @Sendable (URL) -> Bool)?
    /// Moves a file to the Trash. Nil: this system can't.
    public var trash: (@MainActor @Sendable (URL) -> Bool)?
    public var launchctl = "/bin/launchctl"
    /// Where the retired connector app may be.
    public var applicationDirectories: [String] = []

    public init(bundledGalopin: String?, bundledNode: String?, supportDirectory: String, homeDirectory: String,
                processEnvironment: [String: String], isMac: Bool, openBrowser: @escaping @MainActor @Sendable (URL) -> Void) {
        self.bundledGalopin = bundledGalopin; self.bundledNode = bundledNode; self.supportDirectory = supportDirectory
        self.homeDirectory = homeDirectory; self.processEnvironment = processEnvironment; self.isMac = isMac
        self.openBrowser = openBrowser
        toolDirectories = [homeDirectory + "/.opencode/bin", homeDirectory + "/.local/bin",
                           "/opt/homebrew/bin", "/usr/local/bin", homeDirectory + "/.claude/local"]
    }

    public static func ps() -> [ProcessScan.Row] {
        let r = Command.run(executable: "/bin/ps", arguments: ProcessScan.psArguments,
                            environment: ["LC_ALL": "C", "LANG": "C"], timeout: 5)
        return r.code == 0 ? ProcessScan.parse(r.output) : []
    }
}

/// The sign-in the engine works for.
public struct ComputerAccount: Sendable {
    public var client: CereaClient
    /// Server and user, the same for every launch; empty when not known yet.
    public var key: String
    public init(client: CereaClient, key: String) { self.client = client; self.key = key }
}

/// What is remembered between launches, in a 0600 file of the support directory. No tokens.
struct ComputerChoices: Codable, Equatable {
    struct Server: Codable, Equatable {
        var address: String, origin: String, identityProvider: String
        var issuer: String?, clientID: String?

        init(_ s: Pairing.Server) {
            address = s.address; origin = s.origin; identityProvider = s.identityProvider
            issuer = s.issuer; clientID = s.clientID
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
            origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
            identityProvider = try c.decodeIfPresent(String.self, forKey: .identityProvider) ?? ""
            issuer = try c.decodeIfPresent(String.self, forKey: .issuer)
            clientID = try c.decodeIfPresent(String.self, forKey: .clientID)
        }

        var pairing: Pairing.Server {
            Pairing.Server(address: address, origin: origin, identityProvider: identityProvider, issuer: issuer, clientID: clientID)
        }
    }

    /// The computer one account connected.
    struct Record: Codable, Equatable {
        var directory: String
        var takenOver = false
        /// The user switched galopin off.
        var off = false
        /// Shared folders were turned on once, or the user used the switch.
        var foldersDecided = false
        var foldersPending = false
        /// The switch waits for a recent sign-in: asked again after one, or when the user acts.
        var foldersWaiting = false
        /// A new pairing the server has not yet listed for this account: no folders are added.
        var unverified = false
        /// While unverified: the sign-in provider named another address for it, so only the server
        /// seeing it online counts.
        var accountDoubted = false
        /// Being made again with (`on`) or without (`off`) coding agents: until galopin has saved
        /// the new pairing, the one from before is put back.
        var switching: String?
        /// Made again and not yet shown by the server for this account.
        var proving: String?
        /// A pairing made again was not this account's: the user is asked about the browser before
        /// the next one.
        var askBrowser = false
        /// The user's own plan was switched, and no start has rewritten Vibe's config since.
        var planPending = false
        /// A Vibe's `allowFreeModels` that is the user's own choice: switching the plan off keeps it.
        var ownFreeModels = false
        /// The pairing as this app last took it, without its tokens (a hash): a change made elsewhere,
        /// by `galopin enroll` in Terminal, is checked before it is run.
        var seen: String?
        /// The user keeps a second pairing on this Mac beside this one, for now (a hash of its
        /// computer's machine id).
        var keptBoth: String?
        /// The app's own pairing that another one is taking the place of: removed once that one is up.
        var replacing: String?
        var server: Server

        init(directory: String, takenOver: Bool = false, server: Server) {
            self.directory = directory; self.takenOver = takenOver; self.server = server
        }

        /// A file of an older or newer app lacks fields: they keep their defaults. Only the
        /// directory has none.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            directory = try c.decode(String.self, forKey: .directory)
            takenOver = try c.decodeIfPresent(Bool.self, forKey: .takenOver) ?? false
            off = try c.decodeIfPresent(Bool.self, forKey: .off) ?? false
            foldersDecided = try c.decodeIfPresent(Bool.self, forKey: .foldersDecided) ?? false
            foldersPending = try c.decodeIfPresent(Bool.self, forKey: .foldersPending) ?? false
            foldersWaiting = try c.decodeIfPresent(Bool.self, forKey: .foldersWaiting) ?? false
            unverified = try c.decodeIfPresent(Bool.self, forKey: .unverified) ?? false
            accountDoubted = try c.decodeIfPresent(Bool.self, forKey: .accountDoubted) ?? false
            switching = try c.decodeIfPresent(String.self, forKey: .switching)
            proving = try c.decodeIfPresent(String.self, forKey: .proving)
            askBrowser = try c.decodeIfPresent(Bool.self, forKey: .askBrowser) ?? false
            planPending = try c.decodeIfPresent(Bool.self, forKey: .planPending) ?? false
            ownFreeModels = try c.decodeIfPresent(Bool.self, forKey: .ownFreeModels) ?? false
            seen = try c.decodeIfPresent(String.self, forKey: .seen)
            keptBoth = try c.decodeIfPresent(String.self, forKey: .keptBoth)
            replacing = try c.decodeIfPresent(String.self, forKey: .replacing)
            server = try c.decodeIfPresent(Server.self, forKey: .server)
                ?? Server(Pairing.Server(address: "", origin: "", identityProvider: ""))
        }
    }

    var accounts: [String: Record] = [:]
    /// The user was asked about the old background service, or the retired connector app.
    var serviceAnswered = false
    var connectorAnswered = false
    /// Records of the file that could not be read.
    private(set) var unreadable = 0

    enum CodingKeys: String, CodingKey { case accounts, serviceAnswered, connectorAnswered }

    init() {}

    /// One record at a time: a bad one does not take the others with it.
    private struct Attempt: Decodable {
        var record: Record?
        init(from decoder: any Decoder) throws { record = try? Record(from: decoder) }
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let found = try c.decodeIfPresent([String: Attempt].self, forKey: .accounts) ?? [:]
        accounts = found.compactMapValues(\.record)
        serviceAnswered = try c.decodeIfPresent(Bool.self, forKey: .serviceAnswered) ?? false
        connectorAnswered = try c.decodeIfPresent(Bool.self, forKey: .connectorAnswered) ?? false
        unreadable = found.count - accounts.count
    }

    static func file(_ support: String) -> String { support + "/this-computer.json" }

    /// A file that can't be read is set aside, so that the next save does not write over it.
    static func read(_ support: String) -> ComputerChoices {
        let path = file(support)
        guard FileManager.default.fileExists(atPath: path) else { return ComputerChoices() }
        let aside = "\(path).unreadable-\(Int(Date().timeIntervalSince1970 * 1000))"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let found = try? JSONDecoder().decode(ComputerChoices.self, from: data) {
            // A copy keeps the bad record: the next save leaves it out.
            if found.unreadable > 0 { try? FileManager.default.copyItem(atPath: path, toPath: aside) }
            return found
        }
        try? FileManager.default.moveItem(atPath: path, toPath: aside)
        return ComputerChoices()
    }

    func write(_ support: String) throws {
        try StableCopy.ensurePrivateDirectory(support)
        let target = Self.file(support)
        let temporary = target + "." + UUID().uuidString
        guard FileManager.default.createFile(atPath: temporary, contents: try JSONEncoder().encode(self),
                                             attributes: [.posixPermissions: 0o600]),
              rename(temporary, target) == 0 else {
            try? FileManager.default.removeItem(atPath: temporary)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

/// galopin's one-run-per-pairing lock: `<credentials>.running`, held with flock, naming its holder.
enum InstanceLock {
    struct Holder: Equatable { var pid: Int32? }

    /// Nil when nothing holds it.
    static func holder(credentialsFile: String) -> Holder? {
        let path = credentialsFile + ".running"
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return nil
        }
        let text = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Holder(pid: text.flatMap { Int32($0) }.flatMap { $0 > 1 ? $0 : nil })
    }

    /// Ends the galopin holding this pairing, and only that: the holder must be a `galopin run`
    /// of this user, and still the same process (pid, user, start time, command) at the signal.
    /// False when nothing could be ended safely. Blocks.
    static func stopHolder(credentialsFile: String, processes: () -> [ProcessScan.Row]) -> Bool {
        guard let pid = holder(credentialsFile: credentialsFile)?.pid, pid != getpid() else { return false }
        let uid = getuid()
        guard let target = processes().first(where: { $0.pid == pid }), target.uid == uid, target.started != nil,
              ProcessScan.isGalopinRun(target.command) else { return false }
        func signal(_ number: Int32) -> Bool {
            let now = processes()
            guard holder(credentialsFile: credentialsFile)?.pid == pid,
                  now.contains(where: { $0.pid == pid && $0.started == target.started }),
                  ProcessScan.isStillTheSame(now, target, uid: uid) else { return false }
            return kill(pid, number) == 0
        }
        func released(within seconds: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                // Gone, or another has taken the lock: either way this one is done.
                if holder(credentialsFile: credentialsFile)?.pid != pid { return true }
                Thread.sleep(forTimeInterval: 0.05)
            } while Date() < end
            return false
        }
        guard signal(SIGTERM) else { return false }
        if released(within: 8) { return true }
        return signal(SIGKILL) && released(within: 3)
    }
}

/// Pairings other apps made here: galopin's own directory (the command line, and the Electron
/// app's first profile) and the Electron app's other profiles (desktop/src/main/profiles.ts).
enum OtherPairings {
    static func directories(home: String, environment: [String: String], isMac: Bool) -> [String] {
        var found = [GalopinHome.defaultGalopinDirectory(home: home, environment: environment, isMac: isMac)]
        let base = isMac ? home + "/Library/Application Support"
            : environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        // Electron names its userData after the product, or after the package when that is not set.
        for name in ["Cerea", "cerea-desktop"] {
            let profiles = base + "/" + name + "/profiles"
            for id in ((try? FileManager.default.contentsOfDirectory(atPath: profiles)) ?? []).sorted() {
                found.append(profiles + "/" + id + "/galopin")
            }
        }
        return found
    }
}

/// The last lines galopin wrote, without secrets.
final class ComputerLog: @unchecked Sendable {
    static let limit = 200
    private let lock = NSLock()
    private var kept: [String] = []
    private var ids: Set<String> = []
    private var idFiles: Set<String> = []
    private let changed: @Sendable () -> Void

    init(changed: @escaping @Sendable () -> Void) { self.changed = changed }

    var lines: [String] { lock.lock(); defer { lock.unlock() }; return kept }

    /// The machine id beside these credentials is never written.
    func hide(credentialsFile: String) {
        lock.lock(); defer { lock.unlock() }
        idFiles.insert(credentialsFile)
    }

    func add(_ line: String) {
        lock.lock()
        for file in idFiles { if let id = Pairing.machineID(credentialsFile: file) { ids.insert(id) } }
        kept.append(Self.redact(line, ids: ids))
        if kept.count > Self.limit { kept.removeFirst(kept.count - Self.limit) }
        lock.unlock()
        changed()
    }

    func redact(_ text: String) -> String {
        lock.lock(); defer { lock.unlock() }
        for file in idFiles { if let id = Pairing.machineID(credentialsFile: file) { ids.insert(id) } }
        return Self.redact(text, ids: ids)
    }

    func clear() {
        lock.lock(); kept = []; lock.unlock()
    }

    private static let patterns: [(String, String)] = [
        (#"authorize-url:.*"#, "authorize-url: [hidden]"),
        (#"(https?://[^\s"'?#]+)[?#][^\s"']*"#, "$1?[hidden]"),
        (#"(?i)(bearer )[^\s"']+"#, "$1[hidden]"),
        (#"cerea_(at|rt)_[A-Za-z0-9_-]+"#, "[hidden]"),
        (#"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_.-]+"#, "[hidden]"),
        (#"(?i)((access_token|refresh_token|id_token|client_secret|code_verifier|device_code|user_code|token|code)(=|"\s*:\s*"))[^\s"'&,}]+"#, "$1[hidden]"),
        (#"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#, "[hidden]"),
        (#"\b[0-9a-fA-F]{24,}\b"#, "[hidden]"),
    ]

    static func redact(_ text: String, ids: Set<String>) -> String {
        var out = text
        for id in ids { out = out.replacingOccurrences(of: id, with: "[hidden]") }
        for (pattern, with) in patterns {
            out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return out
    }
}
#endif
