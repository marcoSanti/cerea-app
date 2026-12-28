#if os(macOS) || os(Linux)
import Foundation

/// The "This computer" screens: this computer's pairing, its galopin, its shared folders and
/// connectors. It turns them into a `ComputerState`, told through `onChange`. See
/// docs/this-computer.md.
///
/// What runs galopin takes turns. Stop, sign-out and quit do not wait for a turn: they end the
/// client, and with it every command and galopin it runs. A later start makes a new one.
@MainActor
public final class ComputerEngine: ComputerActions {
    /// The connectors galopin and the desktop app build in.
    static let filesConnector = "cerea-files"
    static let builtIn: Set<String> = [filesConnector, "cerea-playwright", "cerea-browser"]
    /// The first API revision that names a computer's `machineId`.
    static let revision = 2
    /// How many spaced answers without a taken-over computer make it another account's.
    static let missLimit = 3
    /// Answers count this far apart, and a new pairing the server does not list is given this long.
    static let missSpacing: TimeInterval = 60
    /// How long galopin may be without its connection, the server answering, before the user is told.
    static let linkPatience: TimeInterval = 120
    /// In a pairing's directory of the app's own: whose files these are (a hash).
    static let accountFile = "account"

    let env: ComputerEnvironment
    /// Called after one or more changes.
    public var onChange: (() -> Void)?
    /// Set with the problem `.signInAgain`.
    public internal(set) var reauthentication: Reauthentication?

    var account: ComputerAccount?
    /// Counts accounts: late work of an earlier one does nothing.
    var epoch = 0
    /// Counts Stop and Cancel.
    var stops = 0
    var cancels = 0
    var closed = false

    var binaries: (galopin: String, node: String, version: String)?
    var leftovers: ComputerState.Leftovers?
    var unavailable = false
    var owner = ""
    var server: Pairing.Server?
    var allowed: Bool?
    var choices: ComputerChoices
    var checked = false
    var client: GalopinClient?
    var existing: (directory: String, pairing: ComputerState.ExistingPairing)?
    var computer: Computer?
    var folders: [ComputerState.Folder] = []
    var files: Connector?
    var listed: [Connector] = []
    var codingAgents = false
    var coding = ComputerCoding()
    /// How the account is called in words for the user.
    var accountName = ""
    var accountEmail: String?
    /// The user said the browser is signed in to this account.
    var browserChecked = false
    /// The engine install under way, apart from the connection so that it can be stopped alone.
    var engineInstall: GalopinClient?
    /// What engines said their version is, by `EngineVersions.stamp`; nil for one that didn't say.
    var engineVersions: [String: String?] = [:]
    var engineVersionsAsked: Set<String> = []
    /// Counts the installs the user stopped from the list of engines.
    var engineStops = 0
    /// A take-over is asked for or under way, and the engine it installs first.
    var takingOver = false
    var takeOverInstall: ComputerState.TakeOverInstall?
    /// The user's own plan is being switched.
    var changingPlan = false
    /// The connection was started without a Mistral sign-in.
    var signInMissingAtStart = false
    /// Since when galopin has run a pairing made again that the server does not show yet.
    var unprovenSince: TimeInterval?
    var run = ComputerState.Run.off { didSet { watchLock() } }
    /// Watches for another galopin to let the pairing go.
    var lockWatch: Task<Void, Never>?
    /// Starts made since the lock was last seen held: each waits longer.
    var lockTries = 0
    /// An engine is being installed before the connection starts: Stop ends it.
    var installingForStart = false
    /// Another pairing on this Mac for the same server and account, beside this app's own.
    var twin: Twin?
    var lookedForTwin = false
    /// The removal of a replaced connection under way: whoever else asks waits for it.
    var replacedRemoval: Task<Bool, Never>?
    var signingIn = false
    var connectorSignIns: [String: Task<Void, Never>] = [:]
    var changing: Set<String> = []
    /// Switches asked for while one of the same connector was being changed.
    var next: [String: Bool] = [:]
    /// Counted answers, without one listing it in between, that did not list the taken-over computer.
    var misses = 0
    var missedAt: TimeInterval = 0
    /// Since when the server has answered without listing the new pairing, galopin running.
    var unlistedSince: TimeInterval?
    /// Since when galopin has run without its connection, and whether the user was told.
    var unlinked: (since: TimeInterval, told: Bool)?
    /// Counts recent sign-ins made here: a refusal of an earlier request asks for none.
    var signIns = 0
    /// Ends this app's own galopins that an earlier launch left running.
    var orphans: Task<Void, Never>?
    /// An enrolment under way or finished and not yet recorded: what it saves must not be left.
    var enrolling: (number: Int, file: String, before: Data?)?
    var enrolments = 0
    /// Switches the server refused for want of a recent sign-in, to set after it.
    var wanted: [String: Bool] = [:]
    /// Confirming this Mac waits for a recent sign-in too.
    var wantsConfirmation = false
    /// That sign-in was made before the server said that this Mac waits: confirmed once it does.
    var confirmsWhenAsked = false
    /// When a waiting Mac was started with a code, until the server says what became of it.
    var codeGiven: TimeInterval?
    /// For the next start of galopin only: never written to a file or the log.
    var pairCode: String?
    var problem: ComputerState.Problem?
    var working = 0

    var tail: Task<Void, Never>?
    var refreshQueued = false
    var serverRead: Task<Void, Never>?
    var serverReadAgain = false
    var poll: Task<Void, Never>?
    let stopping = DispatchGroup()
    var changeScheduled = false
    var log: ComputerLog!
    let link = ComputerLink()

    public init(environment: ComputerEnvironment) {
        env = environment
        choices = ComputerChoices.read(environment.supportDirectory)
        Self.removeOldCommands(support: environment.supportDirectory)
        log = ComputerLog { [weak self] in
            Task { @MainActor [weak self] in
                self?.settlePlan()
                self?.changed()
            }
        }
        endOrphans()
    }

    /// At launch, whoever is signed in: every recorded pairing, taken-over ones too.
    func endOrphans() {
        let files = choices.accounts.values.map { $0.directory + "/credentials.json" }
        if files.isEmpty { return }
        let (processes, app, isMac) = (env.processes, env.appExecutable, env.isMac)
        // Where `StableCopy` keeps the galopin the app runs.
        let galopin = env.supportDirectory + "/bin/galopin"
        orphans = Task { @MainActor [weak self] in
            await self?.offMain {
                for file in files {
                    _ = Self.endOwnOrphan(credentials: file, galopin: galopin, app: app, isMac: isMac, processes: processes)
                }
            }
        }
    }

    // MARK: State

    public var state: ComputerState {
        var out = ComputerState()
        out.phase = phase
        out.name = computer?.name ?? ""
        out.machineID = computer?.machineId
        out.folders = folders
        out.foldersHeld = folders.isEmpty && record.map {
            ($0.unverified || $0.proving != nil || $0.switching != nil) && PairingBackup.holdsShares($0.directory)
        } == true
        out.foldersOn = files?.enabled ?? false
        out.connectors = listed.map { item in
            let status: ComputerState.Connector.Status
            if connectorSignIns[item.id] != nil {
                status = .signingIn
            } else {
                switch item.status {
                case "ready": status = .ready
                case "needs_sign_in": status = .signInNeeded
                default: status = .failed(item.computer?.reason ?? "Not available.")
                }
            }
            return .init(id: item.id, name: item.computer?.server ?? item.name, summary: item.computer?.description ?? "",
                         enabled: item.enabled, status: status, changing: changing.contains(item.id))
        }
        out.codingAgents = codingAgents
        out.coding = codingState
        out.takeOverInstall = takeOverInstall
        out.listedTwice = listedTwice
        out.version = binaries?.version ?? ""
        out.leftovers = leftovers
        out.log = log.lines
        out.problem = problem
        // Waiting for the server to list a new pairing: the folders wait, Stop does not.
        out.confirming = working == 0 && verifying
        out.busy = working > 0 || verifying
        return out
    }

    var record: ComputerChoices.Record? { choices.accounts[owner] }

    var verifying: Bool { listingAwaited && problem != .offline }

    /// A new pairing whose galopin is up or coming up, not yet listed by the server.
    var listingAwaited: Bool {
        guard connected?.unverified == true else { return false }
        switch run {
        case .starting, .running: return true
        default: return false
        }
    }

    /// Paired by this account, or taken over by it, and the pairing is still there.
    var connected: ComputerChoices.Record? {
        guard let server, let record,
              Pairing.check(credentialsFile: record.directory + "/credentials.json", server: server) == .ok else { return nil }
        return record
    }

    var phase: ComputerState.Phase {
        if unavailable { return .unavailable }
        if account == nil { return .checking }
        if allowed == false { return .notAllowed }
        if signingIn { return .signingIn }
        if !checked { return .checking }
        if connected != nil {
            if case .running = run { return .connected(.running(online: computer?.online ?? false)) }
            return .connected(run)
        }
        return .notConnected(existing: existing?.pairing)
    }

    func changed() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            changeScheduled = false
            onChange?()
        }
    }

    // MARK: The account

    /// Who is signed in; nil after sign-out. Another account or server stops galopin.
    public func setAccount(_ new: ComputerAccount?) {
        if closed { return }
        if let new, let old = account, old.client.session.server == new.client.session.server,
           old.key == new.key || old.key.isEmpty || new.key.isEmpty {
            account = ComputerAccount(client: new.client, key: new.key.isEmpty ? old.key : new.key)
            return
        }
        if new == nil && account == nil { return }
        reset()
        account = new
        changed()
        if new != nil { refresh() }
    }

    func reset() {
        epoch += 1
        retire()
        lockTries = 0; replacedRemoval = nil; installingForStart = false; twin = nil; lookedForTwin = false
        endInstall(); engineInstall = nil
        takingOver = false; takeOverInstall = nil; changingPlan = false; signInMissingAtStart = false
        link.reset()
        coding = ComputerCoding(); accountName = ""; accountEmail = nil; browserChecked = false; unprovenSince = nil; leftovers = nil
        tail = nil
        refreshQueued = false
        serverRead?.cancel(); serverRead = nil
        poll?.cancel(); poll = nil
        connectorSignIns.values.forEach { $0.cancel() }
        connectorSignIns = [:]
        owner = ""; server = nil; allowed = nil; checked = false; existing = nil; computer = nil
        folders = []; files = nil; listed = []; codingAgents = false; run = .off; signingIn = false
        changing = []; next = [:]; misses = 0; unlistedSince = nil; wanted = [:]; problem = nil; reauthentication = nil; working = 0
        wantsConfirmation = false; confirmsWhenAsked = false; codeGiven = nil; pairCode = nil; coding.confirmsHere = true
        log.clear()
    }

    // MARK: Turns

    /// Runs after what was asked before. `busy`: the buttons wait.
    func enqueue(busy: Bool = true, _ body: @escaping @MainActor () async -> Void) {
        if closed || account == nil { return }
        if busy { working += 1; changed() }
        let before = tail
        let mine = epoch
        tail = Task { @MainActor [weak self] in
            await before?.value
            guard let self, mine == epoch, !closed else { return }
            await body()
            guard mine == epoch else { return }
            if busy { working -= 1 }
            changed()
        }
    }

    /// Blocking work, off the main actor.
    func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            DispatchQueue.global().async { done.resume(returning: body()) }
        }
    }

    /// Ends the client with its commands and galopin. It takes a moment: `stopped()` waits for it.
    func retire() {
        guard let old = client else { return }
        client = nil
        DispatchQueue.global().async(group: stopping) { old.shutdown() }
    }

    /// Ends an engine install under way, without holding up the main thread: `stopped()` waits for
    /// it too.
    func endInstall() { engineInstall?.shutdown(in: stopping) }

    func stopped() async {
        let group = stopping
        await offMain { group.wait() }
    }

    func client(for record: ComputerChoices.Record) -> GalopinClient? {
        if let client, client.home.galopinDirectory == record.directory { return client }
        retire()
        guard let binaries else { return nil }
        let home = home(record.directory, takenOver: record.takenOver)
        do {
            try home.prepare(home: env.homeDirectory, environment: env.processEnvironment, isMac: env.isMac)
            if !record.takenOver { try mark(record.directory) }
        } catch {
            log.add("error: \(error)")
            problem = .other
            return nil
        }
        log.hide(credentialsFile: home.credentialsFile)
        let log = log!
        let made = GalopinClient(executable: binaries.galopin, home: home,
                                 environment: withToolDirectories(home.environment(base: env.processEnvironment,
                                                                                  nodeBinDirectory: binaries.node)),
                                 // The log tells the engine, which then reads the link: the link is first.
                                 onLine: { [link] in link.received($0); log.add($0) })
        client = made
        return made
    }

    func home(_ directory: String, takenOver: Bool) -> GalopinHome {
        takenOver ? GalopinHome(support: env.supportDirectory, takingOver: directory)
            : GalopinHome(support: env.supportDirectory, directory: directory)
    }

    var ownerHash: String { Digest256.hex(of: Data(owner.utf8)) }

    /// The app's own places for this account's pairing: the usual one, or one beside it.
    var ownPlaces: [String] {
        let main = env.supportDirectory + "/galopin"
        return [main, main + "-" + ownerHash.prefix(12)]
    }

    func isMarkedOurs(_ directory: String) -> Bool {
        (try? String(contentsOfFile: directory + "/" + Self.accountFile, encoding: .utf8)) == ownerHash
    }

    /// Where a new pairing of this account goes: where its files already are, else the app's own
    /// folder, or one beside it when that holds another account's or server's pairing, shared
    /// folders or connectors, which are left as they are.
    var ownDirectory: String {
        if let record, !record.takenOver { return record.directory }
        if let ours = ownPlaces.first(where: isMarkedOurs) { return ours }
        let main = ownPlaces[0]
        let fm = FileManager.default
        let taken = ["credentials.json", Self.accountFile, "files.json", "mcp.json"]
            .contains { fm.fileExists(atPath: main + "/" + $0) }
        return taken ? ownPlaces[1] : main
    }

    /// A pairing of this account and server that is in the app's own place with no record of it
    /// (a lost or damaged this-computer.json) is used, not made again.
    func adopt() {
        guard connected == nil, let server, !owner.isEmpty else { return }
        let found = ownPlaces.first {
            let file = $0 + "/credentials.json"
            return isMarkedOurs($0) && Pairing.check(credentialsFile: file, server: server) == .ok
                && !Pairing.revoked(credentialsFile: file) && Pairing.machineID(credentialsFile: file) != nil
        }
        guard let found else { return }
        var record = ComputerChoices.Record(directory: found, server: .init(server))
        record.unverified = true
        choices.accounts[owner] = record
        save()
    }

    func mark(_ directory: String) throws {
        try Data(ownerHash.utf8).write(to: URL(fileURLWithPath: directory + "/" + Self.accountFile), options: .atomic)
    }

    func rename(aside path: String) throws {
        let stamp = Int(env.pacing.now().timeIntervalSince1970 * 1000)
        try FileManager.default.moveItem(atPath: path, toPath: "\(path).unpaired-\(stamp)")
    }

    /// The user disconnected. The app's own directory is set aside whole, so that the next pairing
    /// does not get its shared folders and connectors; of another app's, only the credentials.
    func setAside(_ record: ComputerChoices.Record) throws {
        try rename(aside: record.takenOver ? record.directory + "/credentials.json" : record.directory)
    }

    /// The server ended the pairing: only the credentials (and the marker saying so) are set aside,
    /// so that this account finds its folders and connectors when it connects again.
    func setAsideCredentials(_ record: ComputerChoices.Record) throws {
        if !record.takenOver { try mark(record.directory) }
        try rename(aside: record.directory + "/credentials.json")
        let revoked = record.directory + "/revoked"
        if !record.takenOver, FileManager.default.fileExists(atPath: revoked) { try rename(aside: revoked) }
    }

    /// Nothing of the pairing is remembered or shown any more.
    func drop() {
        choices.accounts[owner] = nil
        save()
        computer = nil; folders = []; files = nil; listed = []; codingAgents = false
        coding.confirmation = .unknown; coding.ownPlan = nil; coding.restartForSignIn = false; unprovenSince = nil
        twin = nil; lookedForTwin = false
        wanted = [:]; next = [:]; misses = 0; unlistedSince = nil
    }

    /// The computer was removed or revoked on the server: galopin says so for good.
    var isRemoved: Bool {
        guard let record = connected else { return false }
        return client?.run?.exitedRevoked == true || Pairing.revoked(credentialsFile: record.directory + "/credentials.json")
    }

    /// Lets go of a removed pairing. Its galopin has ended.
    func forgetRemoved(_ record: ComputerChoices.Record) {
        poll?.cancel()
        retire()
        run = .off
        var failed = false
        // Held while the pairing was not proven: they stay for the same account.
        if record.unverified || record.proving != nil || record.switching != nil {
            do { try PairingBackup.releaseShares(record.directory) } catch { failed = true }
        }
        do { try setAsideCredentials(record) } catch { failed = true }
        drop()
        existing = nil
        checked = true
        problem = failed ? .other : .removed
        changed()
    }

    /// The same when its galopin may still run: the marker is there before it has ended.
    func endRemoved() async {
        guard isRemoved, let record = connected else { return }
        let mine = epoch
        poll?.cancel()
        retire()
        run = .off
        await stopped()
        guard mine == epoch, connected == record else { return }
        forgetRemoved(record)
    }

    func save() {
        do { try choices.write(env.supportDirectory) } catch { problem = .other }
    }

    func update(_ change: (inout ComputerChoices.Record) -> Void) {
        guard var record else { return }
        change(&record)
        choices.accounts[owner] = record
        save()
    }

    // MARK: Reading

    public func refresh() {
        guard !refreshQueued, !closed, account != nil else { return }
        refreshQueued = true
        enqueue(busy: false) { [weak self] in
            guard let self else { return }
            refreshQueued = false
            await check()
        }
    }

    func prepareBinaries() async {
        if binaries != nil { return }
        let (galopin, node, support) = (env.bundledGalopin, env.bundledNode, env.supportDirectory)
        let base = env.processEnvironment
        binaries = await offMain { () -> (String, String, String)? in
            guard let galopin, let node,
                  let copy = try? StableCopy.ensureGalopin(bundled: galopin, supportDirectory: support),
                  let runtime = try? StableCopy.ensureNode(bundled: node, supportDirectory: support) else { return nil }
            let r = Command.run(executable: copy, arguments: ["version"], environment: base, timeout: 30)
            guard r.code == 0 else { return nil }
            return (copy, runtime.binDirectory, r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }.map { (galopin: $0.0, node: $0.1, version: $0.2) }
        unavailable = binaries == nil
    }

    /// Reads everything again and brings galopin to what it should be.
    func check() async {
        let mine = epoch
        await prepareBinaries()
        guard mine == epoch, binaries != nil, let account else { return }
        readLeftovers()
        // Who and where.
        if server == nil {
            let address = account.client.session.server.absoluteString
            let find = env.findServer
            var found = await offMain { find(address) }
            if found == nil { found = choices.accounts[account.key]?.server.pairing }
            guard mine == epoch else { return }
            if let found, found.address == address { server = found }
        }
        do {
            let me = try await account.client.me()
            let discovery = try await account.client.session.discovery()
            guard mine == epoch else { return }
            allowed = discovery.revision >= Self.revision && me.features["localConnectors"] == true
            coding.allowed = me.features["agents"] == true
            accountName = me.user.flatMap { $0.email ?? $0.username ?? $0.name } ?? ""
            accountEmail = me.user?.email
            if owner.isEmpty {
                // As `ChatEngine` makes the key, for when it does not have one yet.
                let user = me.user.flatMap { $0.id ?? $0.username ?? $0.email } ?? ""
                owner = account.key.isEmpty
                    ? ChatEngine.shown(account.client.session.server.absoluteString) + "\n" + user : account.key
            }
            if problem == .offline { problem = nil }
        } catch {
            guard mine == epoch else { return }
            note(error)
            if owner.isEmpty { owner = account.key }
        }
        if allowed == false {
            retire()
            run = .off
            return
        }
        guard server != nil, !owner.isEmpty else {
            problem = .offline
            return
        }
        // A switch the app did not finish (a crash): the pairing from before is put back.
        if record?.switching != nil {
            poll?.cancel()
            retire()
            run = .off
            await orphans?.value
            await stopped()
            guard mine == epoch else { return }
            if restorePairing(owner), problem == Self.notPutBack { problem = nil }
        }
        await endRemoved()
        guard mine == epoch else { return }
        adopt()
        if connected != nil {
            existing = nil
            checked = true
            readPairing()
            readCoding()
            checkTwin()
            await readFolders()
            guard mine == epoch else { return }
            await startIfWanted()
            guard mine == epoch else { return }
            await lookForSignIn()
            guard mine == epoch else { return }
            await readServer()
        } else {
            retire()
            run = .off
            computer = nil; folders = []; files = nil; listed = []; codingAgents = false
            await findExisting()
            checked = true
        }
    }

    func readPairing() {
        guard let record = connected else { return }
        let c = Pairing.Credentials.read(record.directory + "/credentials.json")
        codingAgents = c != nil && c?.mode != "connectors"
    }

    /// Whether this account's computers on the server include that pairing; nil when the server
    /// did not say.
    func listedMachines() async -> Set<String>? {
        guard let api = account?.client else { return nil }
        let mine = epoch
        do {
            let all = try await pages { try await api.computers(cursor: $0) }
            return mine == epoch ? Set(all.compactMap(\.machineId)) : nil
        } catch {
            if mine == epoch { note(error) }
            return nil
        }
    }

    /// Pairings other apps made here with this server, that this account's computers include.
    /// `machines`: the list, when it has just been read; else it is asked for, and none while the
    /// server can't say.
    func otherPairings(listedAs machines: Set<String>? = nil) async -> [OtherPairing] {
        guard let server else { return [] }
        let env = env
        let mine = epoch
        let found = await offMain { () -> [OtherPairing] in
            let support = GalopinHome.resolve(env.supportDirectory)
            return OtherPairings.directories(home: env.homeDirectory, environment: env.processEnvironment, isMac: env.isMac)
                .filter { !GalopinHome.resolve($0).hasPrefix(support + "/") }
                .filter { Pairing.check(credentialsFile: $0 + "/credentials.json", server: server) == .ok }
                .filter { !Pairing.revoked(credentialsFile: $0 + "/credentials.json") }
                .compactMap { directory -> OtherPairing? in
                    let file = directory + "/credentials.json"
                    guard let machine = Pairing.machineID(credentialsFile: file) else { return nil }
                    let credentials = Pairing.Credentials.read(file)
                    return OtherPairing(directory: directory, codingAgents: credentials?.mode != "connectors",
                                        inUse: InstanceLock.holder(credentialsFile: file) != nil,
                                        machine: machine, engine: credentials?.engine)
                }
        }
        guard mine == epoch, !found.isEmpty else { return [] }
        var listed = machines
        if listed == nil { listed = await listedMachines() }
        guard mine == epoch, let listed else { return [] }
        return found.filter { listed.contains($0.machine) }
    }

    /// What the screens say of one.
    func offer(_ other: OtherPairing) -> ComputerState.ExistingPairing {
        let opencode = other.codingAgents && (other.engine ?? "opencode") == "opencode" && findProgram("opencode") == nil
        return .init(codingAgents: other.codingAgents, inUse: other.inUse,
                     engine: other.codingAgents ? missingEngine(other.engine) : nil, opencodeMissing: opencode)
    }

    func findExisting() async {
        guard server != nil else { return }
        let mine = epoch
        let found = await otherPairings()
        guard mine == epoch else { return }
        // The one in use is the one the user means.
        let one = found.first { $0.inUse } ?? found.first
        existing = one.map { ($0.directory, offer($0)) }
    }

    func note(_ error: any Error) {
        if let error = error as? SignInError {
            if case .unavailable = error { problem = .offline }
        } else if let error = error as? APIError, [502, 503, 504].contains(error.status) {
            problem = .offline
        }
    }

    func pages<Item>(_ fetch: (String?) async throws -> Page<Item>) async throws -> [Item] {
        var out: [Item] = [], cursor: String?
        for _ in 0..<50 {
            let page = try await fetch(cursor)
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    var machineID: String? {
        connected.flatMap { Pairing.machineID(credentialsFile: $0.directory + "/credentials.json") }
    }

    /// The computer and its connectors as the server has them. One read at a time.
    func readServer() async {
        if let serverRead {
            serverReadAgain = true
            return await serverRead.value
        }
        let task = Task { @MainActor [weak self] in
            repeat {
                self?.serverReadAgain = false
                await self?.readServerOnce()
            } while self?.serverReadAgain == true && !Task.isCancelled
            self?.serverRead = nil
        }
        serverRead = task
        await task.value
    }

    func readServerOnce() async {
        let mine = epoch
        guard let client = account?.client, allowed != false, connected != nil else { return }
        do {
            let all = try await pages { try await client.computers(cursor: $0) }
            guard mine == epoch else { return }
            allowed = true
            // By the machine id only: a name is not unique.
            let id = machineID
            computer = id.flatMap { id in all.first { $0.machineId == id } }
            if let computer {
                // Being listed is enough, whatever becomes of the next request.
                await verify()
                let connectors = try await pages { try await client.connectorDetails(cursor: $0) }
                guard mine == epoch else { return }
                let here = connectors.filter { $0.computer?.id == computer.id }
                files = here.first { $0.computer?.server == Self.filesConnector }
                listed = here.filter { !Self.builtIn.contains($0.computer?.server ?? "") }
            } else {
                files = nil
                listed = []
            }
            if problem == .offline { problem = nil }
            checkOwner(id: id)
            checkLink()
            await verify()
            guard mine == epoch else { return }
            await readConfirmation()
            guard mine == epoch else { return }
            await finishReplacing()
            guard mine == epoch else { return }
            if computer != nil { await lookForTwin(listedAs: Set(all.compactMap(\.machineId))) }
            guard mine == epoch else { return }
        } catch {
            guard mine == epoch else { return }
            // Only answers count.
            unlistedSince = nil
            // A server without computers, or not for this user.
            if let error = error as? APIError, [403, 404].contains(error.status) {
                allowed = false
                retire()
                run = .off
            } else {
                note(error)
            }
        }
        changed()
        await turnOnFolders()
    }

    /// A new pairing counts once the server lists its computer for the account signed in here: the
    /// browser may have been signed in as someone else. One it does not list is set aside.
    func verify() async {
        guard let record = connected, record.unverified else {
            unlistedSince = nil
            return
        }
        // With folders held, an old row of this account that is offline says nothing about the new
        // pairing: only one that is online does.
        let held = PairingBackup.holdsShares(record.directory)
        // Signed in under another address: a row that is only listed may be the one from before.
        if let computer, computer.online || (!held && !record.accountDoubted) {
            unlistedSince = nil
            if held {
                let mine = epoch
                do { try PairingBackup.releaseShares(record.directory) } catch {
                    problem = .folder("The shared folders could not be put back.")
                    return
                }
                // While it still counts as new: folders of an earlier pairing are not switched on
                // in chats by themselves.
                await readFolders()
                guard mine == epoch, connected?.directory == record.directory else { return }
            }
            update {
                $0.unverified = false
                $0.accountDoubted = false
            }
            return
        }
        // The server knows a new computer once galopin has reached it: before that, not being
        // listed says nothing about the account.
        guard case .running = run, link.isUp else {
            unlistedSince = nil
            return
        }
        let now = env.pacing.uptime()
        guard let since = unlistedSince else {
            unlistedSince = now
            return
        }
        guard now - since >= Self.missSpacing else { return }
        let mine = epoch
        poll?.cancel()
        retire()
        run = .off
        await stopped()
        guard mine == epoch, let still = connected, still.unverified, still.directory == record.directory else { return }
        retire()
        run = .off
        do {
            try setAsideCredentials(still)
            try PairingBackup.releaseShares(still.directory)
            problem = .otherAccount
        } catch {
            problem = .other
        }
        drop()
        existing = nil
    }

    /// The server answered this app: when galopin still has no connection after a while, something
    /// between them stands in the way, and only the user can look into it.
    func checkLink() {
        guard case .running = run, connected != nil, !link.isUp, computer?.online != true else {
            unlinked = nil
            if problem == .noLink { problem = nil }
            return
        }
        let now = env.pacing.uptime()
        guard let unlinked else {
            unlinked = (now, false)
            return
        }
        // Another problem, such as a folder's, is not written over: this one is said once it is gone.
        guard !unlinked.told, now - unlinked.since >= Self.linkPatience, problem == nil else { return }
        self.unlinked = (unlinked.since, true)
        problem = .noLink
    }

    /// A taken-over pairing the server keeps not listing is not this account's: it is let go, and
    /// left where it is.
    func checkOwner(id: String?) {
        guard let record = connected, record.takenOver, let id, computer == nil,
              !Pairing.revoked(credentialsFile: record.directory + "/credentials.json"), !id.isEmpty else {
            misses = 0
            return
        }
        let now = env.pacing.uptime()
        guard misses == 0 || now - missedAt >= Self.missSpacing else { return }
        misses += 1
        missedAt = now
        guard misses >= Self.missLimit else { return }
        poll?.cancel()
        retire()
        run = .off
        drop()
        existing = nil
        problem = .otherAccount
    }

    /// The feed says a computer or a connector changed, or it was opened again.
    public func computerFeed() {
        guard checked else { return }
        Task { await readServer() }
    }

    // MARK: galopin

    /// This app's own galopin, left running by an earlier launch that ended without stopping it.
    nonisolated static func isOwn(_ command: String, galopin: String, credentials: String) -> Bool {
        let own = galopin + " " + GalopinArguments.withCredentials(["run"], credentials).joined(separator: " ")
        return command == own || command.hasSuffix(" " + own)
    }

    /// Its app is gone. A Mac gives an orphan to launchd (1), so anything else is a parent that
    /// lives: maybe another copy of the app. Linux may give it to another process than 1.
    nonisolated static func isOrphan(_ row: ProcessScan.Row, among rows: [ProcessScan.Row], app: String, isMac: Bool) -> Bool {
        if row.ppid == 1 { return true }
        if isMac { return false }
        return !rows.contains { $0.pid == row.ppid && ($0.command == app || $0.command.hasPrefix(app + " ")) }
    }

    /// Ends the holder of this pairing when it is this app's own galopin and its app is gone. Blocks.
    nonisolated static func endOwnOrphan(credentials: String, galopin: String, app: String, isMac: Bool,
                                                 processes: () -> [ProcessScan.Row]) -> Bool {
        guard let pid = InstanceLock.holder(credentialsFile: credentials)?.pid else { return false }
        let rows = processes()
        guard let row = rows.first(where: { $0.pid == pid }), row.uid == getuid(),
              isOwn(row.command, galopin: galopin, credentials: credentials),
              isOrphan(row, among: rows, app: app, isMac: isMac) else { return false }
        return InstanceLock.stopHolder(credentialsFile: credentials, processes: processes)
    }

    func startIfWanted() async {
        await endRemoved()
        guard let record = connected, !record.off, allowed != false, let server else {
            if connected != nil { run = .off }
            return
        }
        // Half a change that could not be undone may be anybody's pairing.
        if record.switching != nil {
            run = .off
            problem = Self.notPutBack
            return changed()
        }
        // One that gave up stays so until the user, the network or a wake asks again.
        if case .failed = run { return }
        let mine = epoch, since = stops
        await orphans?.value
        await stopped()
        guard mine == epoch, since == stops, let client = client(for: record) else { return }
        if let state = client.run?.state, state != .stopped, state != .gaveUp { return }
        let file = record.directory + "/credentials.json"
        if let holder = InstanceLock.holder(credentialsFile: file) {
            let (processes, app, isMac) = (env.processes, env.appExecutable, env.isMac)
            let galopin = client.executable
            let ended = await offMain {
                Self.endOwnOrphan(credentials: file, galopin: galopin, app: app, isMac: isMac, processes: processes)
            }
            guard mine == epoch, since == stops, self.client === client else { return }
            if !ended {
                run = .heldByAnother(pid: holder.pid)
                return
            }
        }
        guard await pairingReady(client, since: since) else { return }
        // Reading it again took time.
        if let holder = InstanceLock.holder(credentialsFile: file) {
            run = .heldByAnother(pid: holder.pid)
            return
        }
        // Looked at before the start, so that a sign-in made later is told apart.
        if coding.ownPlan == true {
            await lookForSignIn()
            guard mine == epoch, since == stops, self.client === client else { return }
        }
        signInMissingAtStart = coding.mistral == .notFound
        coding.restartForSignIn = false
        run = .starting
        changed()
        let intent = client.intent
        let supervision = env.supervision
        // A pairing made again meanwhile (a Terminal enrolment) is read here before it is run.
        let directory = record.directory
        let shape = record.takenOver ? nil : PairingStamp.shape(directory)
        let unchanged: @Sendable () -> Bool = { shape == nil || PairingStamp.shape(directory) == shape }
        let changedState: @Sendable () -> Void = { [weak self] in Task { @MainActor [weak self] in self?.supervisorChanged() } }
        let once = pairCode.map { ["GALOPIN_PAIR_CODE": $0] } ?? [:]
        pairCode = nil
        let started = await offMain {
            client.startRun(server: server, timing: supervision, onState: { _ in changedState() }, since: intent,
                            once: once, mayRestart: unchanged)
        }
        guard mine == epoch, self.client === client else { return }
        if !started { run = .off }
        if started, problem == Self.planHeld { problem = nil }
        if started, case .takeOverFailed = problem { problem = nil }
        supervisorChanged()
        watch()
    }

    func supervisorChanged() {
        guard let supervisor = client?.run else { return }
        switch supervisor.state {
        case .running: run = .running(online: false)
        case .stopped: run = .off
        case .waitingToRestart, .gaveUp:
            if isRemoved, let record = connected {
                forgetRemoved(record)
                return
            }
            if supervisor.heldBack {
                retire()
                run = .starting
                enqueue(busy: false) { [weak self] in await self?.startAgain() }
            } else if supervisor.lockRefused {
                run = .heldByAnother(pid: supervisor.lockHolder)
                retire()
            } else if supervisor.state == .gaveUp {
                let last = log.lines.last { !$0.hasPrefix("$ ") && !$0.hasPrefix("The connection stopped at once") }
                run = .failed(last ?? "The connection stopped.")
            } else {
                run = .starting
            }
        }
        changed()
    }

    /// The server learns of a galopin a little after it starts: looked for a few times.
    func watch() {
        poll?.cancel()
        let pacing = env.pacing
        poll = Task { @MainActor [weak self] in
            for wait in [1.0, 2, 4, 8, 15, 30] {
                do { try await pacing.sleep(wait) } catch { return }
                guard let self, connected != nil else { return }
                await readServer()
                if computer?.online == true, record?.foldersPending != true, record?.unverified != true, !awaitingAgents,
                   record?.replacing == nil { return }
            }
            // A new pairing is looked for until the server lists it or it is given up.
            // A pairing with coding agents, until the user has confirmed it in the web interface.
            while let self, listingAwaited || awaitingAgents || (record?.replacing != nil && problem == nil && run != .off) {
                do { try await pacing.sleep(listingAwaited || record?.proving != nil ? 10 : 20) } catch { return }
                await readServer()
            }
        }
    }

    public func start() {
        guard connected != nil else { return }
        update { $0.off = false }
        problem = nil
        lockTries = 0
        enqueue { [weak self] in
            guard let self else { return }
            // A pairing still to be put back is tried first.
            if record?.switching != nil { return await check() }
            // One that gave up, or one held: tried anew.
            if case .running = run { return }
            retire()
            run = .off
            await startIfWanted()
        }
    }

    public func stop() {
        stops += 1
        lockTries = 0
        if takeOverInstall != nil || installingForStart { endInstall() }
        if signingIn { cancelConnect() }
        cancelAgents()
        update { $0.off = true }
        poll?.cancel()
        retire()
        run = .off
        computer?.online = false
        changed()
    }

    // MARK: Pairing

    public func connect() {
        guard connected == nil || isRemoved, !signingIn, !takingOver else { return }
        let asked = (cancels: cancels, stops: stops)
        problem = nil
        enqueue { [weak self] in await self?.pair(asked: asked) }
    }

    func pair(asked: (cancels: Int, stops: Int)) async {
        if server == nil { await check() }
        let mine = epoch
        await endRemoved()
        guard mine == epoch else { return }
        problem = nil
        guard asked.cancels == cancels, connected == nil, allowed != false, binaries != nil, let server, !owner.isEmpty else {
            return
        }
        retire()
        await stopped()
        guard mine == epoch, asked.cancels == cancels else { return }
        setAsideUnrecorded()
        // Folders held for a change that was never confirmed come back: the record that says so is
        // about to be replaced. Kept as it is when they can't be.
        if let old = record, old.proving != nil || old.switching != nil {
            do { try PairingBackup.returnShares(old.directory) } catch {
                problem = .other
                return
            }
        }
        let directory = ownDirectory
        // A pairing made for another sign-in provider would refuse every enrolment.
        let old = directory + "/credentials.json"
        if case .other = Pairing.check(credentialsFile: old, server: server) {
            do { try rename(aside: old) } catch {
                problem = .other
                return
            }
        }
        var made = ComputerChoices.Record(directory: directory, server: .init(server))
        made.unverified = true
        // "Connect This Mac on Its Own", beside an offer: the user has chosen two entries for now.
        made.keptBoth = existing.flatMap { Pairing.machineID(credentialsFile: $0.directory + "/credentials.json") }
            .map(Self.machineHash)
        lookedForTwin = false
        guard let client = client(for: made) else { return }
        // Folders shared before (the computer was removed): the browser may sign in as someone else,
        // so the new pairing gets them only once the server has shown whose it is.
        do { try PairingBackup.holdSharesForPairing(directory) } catch {
            problem = .other
            return
        }
        signingIn = true
        changed()
        // Only a pairing already in this account's own place can be there.
        let replace = FileManager.default.fileExists(atPath: client.home.credentialsFile)
        let userHome = env.homeDirectory
        let open = env.openBrowser
        let signIn: @Sendable (URL) -> Void = { [weak self] url in
            Task { @MainActor [weak self] in
                guard let self, epoch == mine, cancels == asked.cancels else { return }
                open(url)
            }
        }
        enrolments += 1
        let number = enrolments
        let api = account?.client
        enrolling = (number, client.home.credentialsFile, try? Data(contentsOf: URL(fileURLWithPath: client.home.credentialsFile)))
        let result = await offMain {
            client.enroll(server: server, options: .init(agent: false), userHome: userHome, replace: replace, openSignIn: signIn)
        }
        // The browser may have been signed in as someone else: told before galopin ever runs.
        var elsewhere = false
        if case .failed = result {} else if mine == epoch, asked.cancels == cancels {
            elsewhere = await signedInElsewhere(client.home.credentialsFile)
        }
        // Cancelled, signed out or quit just as it finished, or failed after saving: a pairing
        // that appeared is not left behind without a record.
        let keep = mine == epoch && asked.cancels == cancels
        let paired = Pairing.check(credentialsFile: directory + "/credentials.json", server: server) == .ok
        if mine == epoch { signingIn = false }
        if case .failed(let why) = result {
            if keep { problem = .pairingFailed(log.redact(why)) }
            await abandon(number, api: mine == epoch ? api : nil)
            return releaseShares(directory)
        }
        if !keep {
            await abandon(number, api: mine == epoch ? api : nil)
            return releaseShares(directory)
        }
        guard paired else {
            problem = .pairingFailed("The connection was not saved.")
            await abandon(number, api: api)
            return releaseShares(directory)
        }
        if elsewhere {
            // Only the credentials: what this account's server lists is not the new pairing's.
            problem = .otherAccount
            setAsideUnrecorded()
            return releaseShares(directory)
        }
        enrolling = nil
        var record = made
        record.off = asked.stops != stops
        record.seen = PairingStamp.shape(directory)
        choices.accounts[owner] = record
        save()
        existing = nil
        checked = true
        run = .off
        readPairing()
        readCoding()
        await readFolders()
        await startIfWanted()
        await readServer()
    }

    func signedInElsewhere(_ file: String) async -> Bool {
        guard let mine = accountEmail else { return false }
        let ask = env.signedInEmail
        return SignedInAccount.differs(await offMain { ask(file) }, from: mine)
    }

    /// Gives held folders back to a directory no pairing was made in.
    func releaseShares(_ directory: String) {
        do { try PairingBackup.releaseShares(directory) } catch { problem = .other }
    }

    /// Sets aside the credentials an enrolment saved and nothing recorded. Returns the machine id
    /// they were for.
    @discardableResult
    func setAsideUnrecorded() -> String? {
        guard let found = enrolling else { return nil }
        enrolling = nil
        guard let now = try? Data(contentsOf: URL(fileURLWithPath: found.file)), now != found.before else { return nil }
        let machine = Pairing.machineID(credentialsFile: found.file)
        try? rename(aside: found.file)
        return machine
    }

    /// The same for one enrolment, then asks the server to remove its computer, if it has it.
    func abandon(_ number: Int, api: CereaClient?) async {
        guard enrolling?.number == number, let id = setAsideUnrecorded(), let api else { return }
        guard let all = try? await pages({ try await api.computers(cursor: $0) }) else { return }
        for found in all where found.machineId == id { try? await api.remove(computer: found.id) }
    }

    public func cancelConnect() {
        cancels += 1
        if takeOverInstall != nil { endInstall() }
        if signingIn {
            signingIn = false
            retire()
        }
        changed()
    }

    public func takeOver(stopOther: Bool) {
        // One at a time: the install before it takes minutes.
        guard !takingOver, !closed, account != nil else { return }
        problem = nil
        takingOver = true
        let asked = (cancels: cancels, stops: stops)
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            await take(stopOther: stopOther, asked: asked)
            guard mine == epoch else { return }
            takingOver = false
            takeOverInstall = nil
        }
    }

    func take(stopOther: Bool, asked: (cancels: Int, stops: Int)) async {
        let mine = epoch
        let since = asked.stops
        guard let server, !owner.isEmpty, allowed != false, binaries != nil else { return }
        // Again for one already taken over that another galopin holds.
        guard let directory = connected?.directory ?? existing?.directory else { return }
        let file = directory + "/credentials.json"
        guard await stillTakeable(directory, server: server), asked.cancels == cancels else { return }
        // An engine the pairing needs is installed while the other app's connection still works.
        let credentials = Pairing.Credentials.read(file)
        if credentials?.mode != "connectors", let engine = missingEngine(credentials?.engine) {
            guard await installBeforeTakeOver(engine, asked: asked) else { return }
            // Minutes have passed.
            guard await stillTakeable(directory, server: server), asked.cancels == cancels, asked.stops == stops else {
                return
            }
        }
        if connected == nil {
            let own = directory.hasPrefix(env.supportDirectory + "/")
            var record = ComputerChoices.Record(directory: directory, takenOver: !own, server: .init(server))
            record.off = since != stops
            choices.accounts[owner] = record
        }
        update { $0.off = since != stops }
        existing = nil
        checked = true
        readPairing()
        readCoding()
        retire()
        await stopped()
        guard mine == epoch else { return }
        var stoppedOther = false
        if stopOther, since == stops, InstanceLock.holder(credentialsFile: file) != nil {
            let processes = env.processes
            let ended = await offMain { InstanceLock.stopHolder(credentialsFile: file, processes: processes) }
            guard mine == epoch else { return }
            stoppedOther = ended
            // Its app may start it again.
            if ended { try? await env.pacing.sleep(env.settle) }
            guard mine == epoch else { return }
        }
        await readFolders()
        if let holder = InstanceLock.holder(credentialsFile: file) {
            if stopOther, since == stops { problem = .takeOverFailed(stoppedOther ? "" : "The other app could not be stopped. Quit it, then try again.") }
            run = .heldByAnother(pid: holder.pid)
        } else {
            run = .off
            await startIfWanted()
        }
        await readServer()
    }

    /// The pairing is still there, and one not yet taken over is still this account's.
    func stillTakeable(_ directory: String, server: Pairing.Server) async -> Bool {
        let mine = epoch
        let file = directory + "/credentials.json"
        guard Pairing.check(credentialsFile: file, server: server) == .ok else {
            problem = .takeOverFailed("That pairing is no longer there.")
            await findExisting()
            return false
        }
        if connected != nil { return true }
        if Pairing.revoked(credentialsFile: file) {
            existing = nil
            problem = .removed
            return false
        }
        // The account is checked again: the offer may be old.
        let machine = Pairing.machineID(credentialsFile: file)
        let machines = await listedMachines()
        guard mine == epoch else { return false }
        guard let machines else {
            existing = nil
            if problem == nil { problem = .other }
            return false
        }
        guard let machine, machines.contains(machine) else {
            existing = nil
            problem = .otherAccount
            return false
        }
        return true
    }

    /// The engine a coding-agent pairing names that the app has no copy of.
    func missingEngine(_ engine: String?) -> String? {
        guard let engine, GalopinArguments.ownEngines.contains(engine), ownCopy(engine) == nil else { return nil }
        return engine
    }

    /// False when nothing may be taken over: the install failed, was cancelled, or never began.
    func installBeforeTakeOver(_ engine: String, asked: (cancels: Int, stops: Int)) async -> Bool {
        guard asked.cancels == cancels, asked.stops == stops else { return false }
        if engineInstall != nil {
            problem = .engine("An engine is being installed. Try again when it is done.")
            return false
        }
        let mine = epoch
        let stopped = engineStops
        readEngines()
        takeOverInstall = .init(engine: engine, line: "")
        changed()
        let failure = await install(engine)
        guard mine == epoch else { return false }
        takeOverInstall = nil
        changed()
        guard asked.cancels == cancels, asked.stops == stops else { return false }
        if let failure {
            problem = .engine(failure)
            return false
        }
        if ownCopy(engine) != nil { return true }
        if stopped == engineStops { problem = .engine("\(ComputerCoding.name(engine)) could not be installed.") }
        return false
    }

    public func disconnect() {
        guard connected != nil else { return }
        stops += 1
        if takeOverInstall != nil || installingForStart { endInstall() }
        problem = nil
        poll?.cancel()
        cancelAgents()
        update { $0.off = true }
        retire()
        run = .off
        enqueue { [weak self] in await self?.forget() }
    }

    func forget() async {
        let mine = epoch
        await stopped()
        guard mine == epoch, connected != nil, let api = account?.client else { return }
        // A connection still being replaced goes first: left behind, it would be used again.
        guard await removeReplaced() else {
            if mine == epoch, problem == nil {
                refuseTwice("This app's earlier connection is in use, so nothing was removed. Quit whatever uses it, then disconnect again.")
            }
            return
        }
        guard mine == epoch, let record = connected else { return }
        // The server first: with the pairing gone this computer could not be found again.
        do {
            if let id = machineID {
                let all = try await pages { try await api.computers(cursor: $0) }
                for found in all where found.machineId == id {
                    try await api.remove(computer: found.id)
                }
            }
        } catch let error as APIError where error.status == 404 {
            // Gone already, or a server that has no computers.
        } catch {
            guard mine == epoch else { return }
            note(error)
            if problem != .offline { problem = .other }
            return
        }
        guard mine == epoch else { return }
        retire()
        await stopped()
        guard mine == epoch else { return }
        do {
            try setAside(record)
        } catch {
            problem = .other
            return
        }
        drop()
        await findExisting()
    }

    // MARK: Folders

    struct Listing: Decodable {
        struct Entry: Decodable {
            var path: String
            var write: Bool?
            var missing: Bool?
            var kind: String?
        }
        var folders: [Entry]
    }

    func files(_ arguments: [String]) async -> RunResult? {
        guard let record = connected, let client = client(for: record) else { return nil }
        let args = ["files"] + arguments
        return await offMain { client.exec(args, timeout: 60) }
    }

    func readFolders() async {
        let mine = epoch
        guard let r = await files(["list", "--json"]), mine == epoch else { return }
        // Only what is printed as one object; galopin's notes come before it.
        guard r.code == 0, let at = r.output.firstIndex(of: "{"),
              let found = try? JSONDecoder().decode(Listing.self, from: Data(r.output[at...].utf8)) else {
            if client != nil { problem = .folder(log.redact(r.failureReason)) }
            return
        }
        // A coding agent's workspaces are listed too: they are not shared folders, nor changed here.
        folders = found.folders.filter { $0.kind != "workspace" }
            .map { .init(path: $0.path, write: $0.write ?? false, missing: $0.missing ?? false) }
        // Folders found on a new pairing were chosen for an earlier one. The new computer's switch is
        // off, and adding another folder must not turn all of them on: the user does.
        if record?.unverified == true, !folders.isEmpty { update { $0.foldersDecided = true } }
        changed()
    }

    /// `also`: a second command, run when the first one worked.
    func changeFolders(_ arguments: [String], also: [String]? = nil,
                               then: @escaping @MainActor () async -> Void = {}) {
        guard connected != nil else { return }
        problem = nil
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            guard var r = await files(arguments), mine == epoch else { return }
            if r.code == 0, let also {
                guard let second = await files(also), mine == epoch else { return }
                r = second
            }
            await readFolders()
            guard mine == epoch else { return }
            if r.code != 0 {
                problem = .folder(log.redact(r.failureReason))
            } else {
                await then()
            }
        }
    }

    /// Absolute or from "~": anything else could be read as a flag.
    func folder(_ path: String) -> String? {
        let full = GalopinArguments.expandHome(path, home: env.homeDirectory)
        return full.hasPrefix("/") ? full : nil
    }

    public func addFolder(_ path: String, write: Bool) {
        guard let path = folder(path) else { problem = .folder("That is not a folder."); return changed() }
        if waitsForServer() { return }
        // galopin keeps the write access of a folder already shared when it is added read-only.
        changeFolders(["add", path] + (write ? ["--write"] : []), also: write ? nil : ["set", path, "--no-write"]) { [weak self] in
            guard let self else { return }
            if record?.foldersDecided == false { update { $0.foldersPending = true } }
            // The user acted: a switch that waited for a sign-in is asked again.
            update { $0.foldersWaiting = false }
            if let files { wanted[files.id] = nil }
            await readServer()
            // The server hears of the folders a moment later.
            if record?.foldersPending == true { watch() }
        }
    }

    /// No folder is shared before the server has listed this computer for this account, nor while
    /// it has not shown whose a pairing made again is.
    func waitsForServer() -> Bool {
        guard connected?.unverified == true || record?.proving != nil || record?.switching != nil else { return false }
        problem = .folder(record?.proving != nil || record?.switching != nil
            ? "Your server hasn't confirmed the last change yet. Try again when this Mac is connected."
            : "Your server doesn't list this computer yet. Try again when it is connected.")
        changed()
        return true
    }

    public func setFolder(_ path: String, write: Bool) {
        guard let path = folder(path), !waitsForServer() else { return }
        changeFolders(["set", path, write ? "--write" : "--no-write"])
    }

    public func removeFolder(_ path: String) {
        guard let path = folder(path) else { return }
        changeFolders(["remove", path])
    }

    /// The first folder's switch, once the server lists the folders connector.
    func turnOnFolders() async {
        guard record?.foldersPending == true, record?.foldersWaiting != true, let files, !changing.contains(files.id), wanted[files.id] == nil else { return }
        if files.enabled {
            update { $0.foldersDecided = true; $0.foldersPending = false }
        } else {
            await set(files.id, enabled: true)
        }
    }

    public func setFoldersOn(_ on: Bool) {
        guard connected != nil else { return }
        problem = nil
        update { $0.foldersDecided = true; $0.foldersPending = on; $0.foldersWaiting = false }
        guard let files else {
            // Nothing is listed until a folder is shared: on is done then.
            return changed()
        }
        wanted[files.id] = nil
        Task { await set(files.id, enabled: on) }
    }

    // MARK: Connectors

    public func setConnector(_ id: String, enabled: Bool) {
        guard listed.contains(where: { $0.id == id }) else { return }
        problem = nil
        wanted[id] = nil
        Task { await set(id, enabled: enabled) }
    }

    func set(_ id: String, enabled: Bool) async {
        let mine = epoch
        guard let api = account?.client else { return }
        // One at a time: the last asked for is set after the one under way.
        if changing.contains(id) {
            next[id] = enabled
            return
        }
        changing.insert(id)
        wanted[id] = nil
        let signIn = signIns
        changed()
        do {
            let now = try await api.setConnector(id, enabled: enabled)
            guard mine == epoch else { return }
            if files?.id == id {
                files?.enabled = now.enabled
                update { $0.foldersDecided = true; $0.foldersPending = false }
            }
            if let i = listed.firstIndex(where: { $0.id == id }) { listed[i].enabled = now.enabled }
        } catch {
            guard mine == epoch else { return }
            if case .reauthRequired(let renewal)? = error as? SignInError {
                if signIn != signIns {
                    // Asked before the new sign-in: asked again with it.
                    if next[id] == nil { next[id] = enabled }
                } else {
                    wanted[id] = enabled
                    if files?.id == id { update { $0.foldersWaiting = true } }
                    reauthentication = renewal
                    problem = .signInAgain
                }
            } else {
                note(error)
                if problem != .offline {
                    let words = (error as? APIError)?.detail ?? ""
                    let why = words.isEmpty ? "It could not be changed." : words
                    problem = files?.id == id ? .folder(why) : .connector(why)
                }
                // Refused: not tried again by itself. Offline or a server error: at the next look.
                if files?.id == id, let status = (error as? APIError)?.status,
                   (400..<500).contains(status), ![401, 408, 429].contains(status) {
                    update { $0.foldersPending = false }
                }
            }
        }
        changing.remove(id)
        changed()
        if let last = next.removeValue(forKey: id) {
            // Off needs no sign-in: what waited for one is not asked for any more.
            if problem == .signInAgain && !last { problem = nil; reauthentication = nil }
            if files?.id == id { update { $0.foldersPending = last } }
            await set(id, enabled: last)
        }
    }

    /// The recent sign-in was made: what waited for it is done.
    public func signedInAgain() {
        signIns += 1
        if problem == .signInAgain { problem = nil }
        reauthentication = nil
        if record?.foldersWaiting == true { update { $0.foldersWaiting = false } }
        let waiting = wanted
        wanted = [:]
        for (id, on) in waiting { Task { await set(id, enabled: on) } }
        if wantsConfirmation {
            wantsConfirmation = false
            confirmsWhenAsked = true
            confirmIfAsked()
        }
        changed()
    }

    public func signInConnector(_ id: String) {
        guard let api = account?.client, listed.contains(where: { $0.id == id }), connectorSignIns[id] == nil else { return }
        problem = nil
        let mine = epoch
        let pacing = env.pacing
        let turns = max(1, Int(env.connectorSignInLimit / 3))
        connectorSignIns[id] = Task { @MainActor [weak self] in
            var failure: String?
            do {
                let address = try await api.signInConnector(id)
                guard let self, mine == epoch, !Task.isCancelled else { return }
                guard let url = Self.safe(address) else {
                    throw APIError(status: 0, code: Open(.bad_response), detail: "The sign-in address is not secure: not opened.")
                }
                env.openBrowser(url)
                var done = false
                for _ in 0..<turns where !done {
                    try await pacing.sleep(3)
                    guard mine == epoch else { return }
                    await readServer()
                    done = listed.first { $0.id == id }?.status == "ready"
                }
                if !done { failure = "The sign-in was not finished." }
            } catch {
                if Task.isCancelled { return }
                let words = (error as? APIError)?.detail ?? ""
                failure = words.isEmpty ? "The sign-in could not be started." : words
            }
            guard let self, mine == epoch, !Task.isCancelled else { return }
            connectorSignIns[id] = nil
            if let failure { problem = .connector(failure) }
            changed()
        }
        changed()
    }

    public func cancelConnectorSignIn(_ id: String) {
        guard let waiting = connectorSignIns.removeValue(forKey: id) else { return }
        waiting.cancel()
        changed()
    }

    /// https, or http to this computer.
    static func safe(_ address: String) -> URL? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return nil }
        return scheme == "https" || (scheme == "http" && ServerProbe.isLoopback(host)) ? url : nil
    }

    public func connectorsFile() -> String? {
        guard account != nil, !owner.isEmpty else { return nil }
        let record = connected
        let directory = record?.directory ?? ownDirectory
        let path = directory + "/mcp.json"
        do {
            try home(directory, takenOver: record?.takenOver ?? false)
                .prepare(home: env.homeDirectory, environment: env.processEnvironment, isMac: env.isMac)
            if record?.takenOver != true { try mark(directory) }
        } catch {
            return nil
        }
        // Made only when nothing is there: never written over.
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd >= 0 {
            let empty = Array("{\"mcpServers\":{}}\n".utf8)
            let written = empty.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
            if written != empty.count { return nil }
        }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    public func dismissProblem() {
        problem = nil
        changed()
    }

    // MARK: The system

    /// Before sleep. galopin is left as it is: it reconnects by itself.
    public func suspend() {
        poll?.cancel()
        unlistedSince = nil
    }

    public func resume() { networkChanged() }

    public func networkChanged() {
        guard checked else { return refresh() }
        if case .failed = run { retire(); run = .off }
        refresh()
        watch()
    }

    /// For quit: stops galopin and waits, at most about 25 seconds. Nothing starts afterwards.
    public func shutdown() {
        endAll()
        if stopping.wait(timeout: .now() + 25) == .success { putBack() }
    }

    /// The same without holding up the main thread, so that the app can stop waiting.
    public func shutdownInBackground() async {
        endAll()
        await stopped()
        putBack()
    }

    /// Once galopin has ended: what an unfinished connection or switch saved.
    private func putBack() {
        setAsideUnrecorded()
        restorePairing(owner)
    }

    func endAll() {
        closed = true
        epoch += 1
        poll?.cancel()
        lockWatch?.cancel()
        connectorSignIns.values.forEach { $0.cancel() }
        endInstall()
        retire()
    }
}
#endif
