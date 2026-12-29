#if os(macOS) || os(Linux)
import Foundation

/// Coding agents on this computer: switched on and off by connecting again, and whether the user
/// has confirmed it in the web interface.
extension ComputerEngine {
    var codingState: ComputerCoding {
        var out = coding
        out.changeable = connected.map { !$0.takenOver } ?? false
        out.signInFirst = browserCheck
        out.planIncomplete = coding.ownPlan != nil && record?.planPending == true && link.refreshSkipped
        out.confirmationURL = account.map { $0.client.session.server.appendingPathComponent("code") }
        return out
    }

    /// The account the browser must be signed in to before the pairing is made again: the last
    /// attempt was not this account's, and one signed in there may need no confirmation again.
    var browserCheck: String? {
        guard record?.askBrowser == true, !browserChecked else { return nil }
        return accountName.isEmpty ? "the account you use here" : accountName
    }

    public func confirmBrowserSignIn() {
        guard record?.askBrowser == true else { return }
        browserChecked = true
        problem = nil
        changed()
    }

    var shimsDirectory: String { env.supportDirectory + "/shims/galopin-shims" }

    /// galopin's PATH: the app's Node first, then the user's, then where tools are usually installed.
    func withToolDirectories(_ environment: [String: String]) -> [String: String] {
        var out = environment
        let listed = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let more = env.toolDirectories.filter { !listed.contains($0) && FileManager.default.fileExists(atPath: $0) }
        out["PATH"] = (listed + more).joined(separator: ":")
        return out
    }

    /// What is on this computer, and what was chosen before.
    func readCoding() {
        readEngines()
        readTools()
        guard let record = connected else { return }
        let fallback = coding.engines.first { $0.installed }?.id ?? "opencode"
        coding.options = AgentPolicy.options(directory: record.directory, fallbackEngine: fallback)
        let vibe = codingAgents && Pairing.Credentials.read(record.directory + "/credentials.json")?.engine == "vibe"
        coding.ownPlan = vibe ? coding.options.ownProviders : nil
        coding.canSignIn = hasVibeSignIn
        if coding.ownPlan != true { coding.restartForSignIn = false }
        if !codingAgents {
            coding.confirmation = .unknown
        }
    }

    // MARK: Switching

    public func enableAgents(_ options: ComputerCoding.Options) {
        guard options.isComplete, coding.allowed == true else { return }
        switchAgents(options.fitted)
    }

    public func disableAgents() { switchAgents(nil) }

    public func cancelAgents() {
        guard coding.switching != nil else { return }
        cancels += 1
        endInstall()
        // A sign-in under way ends with its command; the work under way puts the pairing back.
        if case .installing = coding.switching {} else { retire() }
        changed()
    }

    private func switchAgents(_ options: ComputerCoding.Options?) {
        guard let record = connected, !record.takenOver, !signingIn, coding.switching == nil, record.unverified == false,
              options != nil || codingAgents else { return }
        // The pairing from before the last change is the only good copy until that one is proven,
        // or put back.
        if record.proving != nil || record.switching != nil {
            problem = .agents("Your server hasn't confirmed the last change yet. Try again when this Mac is connected.")
            return changed()
        }
        // Switching on would stop the connection and wait for the install.
        if options != nil && engineInstall != nil {
            problem = .agents("An engine is being installed. Turn coding agents on when it is done.")
            return changed()
        }
        if let name = browserCheck {
            problem = .agents("Sign in to Cerea in your browser as \(name) first.")
            return changed()
        }
        // Said once for one attempt.
        browserChecked = false
        problem = nil
        forgetConfirming()
        coding.switching = options.map { .installing(engine: $0.engine, line: "") } ?? .finishing
        let asked = cancels
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            await makeAgain(options, asked: asked)
            guard mine == epoch else { return }
            coding.switching = nil
        }
    }

    /// Why this choice can't be made here, in words for the user.
    private func refusal(_ options: ComputerCoding.Options) -> String? {
        if !options.anyFolder {
            for folder in options.folders {
                var isDirectory: ObjCBool = false
                let full = GalopinArguments.expandHome(folder, home: env.homeDirectory)
                guard full.hasPrefix("/"), FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return "The folder \(folder) is not there." }
            }
        }
        if options.engine == "opencode" && findProgram("opencode") == nil {
            return "opencode is not installed on this Mac. Install it first, or choose another engine."
        }
        return nil
    }

    /// `options` nil: folders and connectors only. The pairing that works is kept until the new
    /// one is saved, and until the server has shown that it belongs to this account.
    private func makeAgain(_ options: ComputerCoding.Options?, asked: Int) async {
        let mine = epoch
        guard let record = connected, !record.takenOver, let server, binaries != nil, asked == cancels else { return }
        let directory = record.directory
        let account = owner
        if let options {
            if let why = refusal(options) {
                problem = .agents(why)
                return
            }
            if GalopinArguments.ownEngines.contains(options.engine) {
                // With the connection still up: a download takes minutes.
                let failure = await install(options.engine)
                guard mine == epoch, asked == cancels else { return }
                if let failure {
                    problem = .agents(failure)
                    return
                }
            }
        }
        coding.switching = .finishing
        changed()
        poll?.cancel()
        retire()
        run = .off
        await stopped()
        guard mine == epoch, asked == cancels, connected?.directory == directory else { return await startIfWanted() }
        do {
            try PairingBackup.save(directory)
            choices.accounts[account]?.switching = options == nil ? "off" : "on"
            try choices.write(env.supportDirectory)
            if let options { try AgentPolicy.align(directory: directory, with: options) }
            // The browser may sign in as someone else: the new pairing shares no folder until the
            // server has shown whose it is.
            try PairingBackup.holdShares(directory)
        } catch {
            if restorePairing(account) { problem = .agents("The connection's files could not be written.") }
            return await startIfWanted()
        }
        guard let client = client(for: record) else {
            restorePairing(account)
            return
        }
        coding.switching = .signingIn
        changed()
        let pairOptions = options.map(Self.pairOptions) ?? .init(agent: false)
        let userHome = env.homeDirectory
        let open = env.openBrowser
        let signIn: @Sendable (URL) -> Void = { [weak self] url in
            Task { @MainActor [weak self] in
                guard let self, epoch == mine, cancels == asked else { return }
                open(url)
            }
        }
        let result = await offMain {
            client.enroll(server: server, options: pairOptions, userHome: userHome, replace: true, openSignIn: signIn)
        }
        retire()
        await stopped()
        var elsewhere = false
        if case .ok = result, mine == epoch, asked == cancels {
            elsewhere = await signedInElsewhere(directory + "/credentials.json")
        }
        // Cancelled or signed out just as it finished counts as cancelled: nothing changes.
        let kept = mine == epoch && asked == cancels
        let saved = Pairing.check(credentialsFile: directory + "/credentials.json", server: server) == .ok
        var failure: String?
        if case .failed(let why) = result { failure = log.redact(why) } else if !saved { failure = "The connection was not saved." }
        if failure == nil, elsewhere {
            failure = "The browser is signed in as another account than this app. The connection is as it was before."
            choices.accounts[account]?.askBrowser = true
        }
        guard kept, failure == nil else {
            let back = restorePairing(account)
            guard mine == epoch else { return }
            if back, let failure, kept { problem = .agents(failure) }
            readPairing()
            readCoding()
            return await startIfWanted()
        }
        // The same computer to the server, so that what was set up for it stays.
        if options == nil { try? PairingBackup.restore("machine-id", in: directory) }
        choices.accounts[account]?.switching = nil
        choices.accounts[account]?.seen = PairingStamp.shape(directory)
        // The enrolment wrote the engine's config.
        choices.accounts[account]?.planPending = false
        choices.accounts[account]?.proving = options == nil ? "off" : "on"
        save()
        coding.switching = .finishing
        readPairing()
        readCoding()
        unprovenSince = nil
        await readFolders()
        guard mine == epoch else { return }
        // Turning them on here, signed in, is the confirmation. Without a code the server waits for one.
        if options != nil, choices.accounts[account]?.off == false { await takePairCode() }
        guard mine == epoch else { return }
        await startIfWanted()
        pairCode = nil
        await readServer()
        watch()
    }

    /// Asked for when it is used, not ahead: the server ends unused ones.
    private func takePairCode() async {
        let mine = epoch
        pairCode = nil
        guard let api = account?.client else { return }
        do {
            let code = try await api.pairingCode()
            guard mine == epoch else { return }
            pairCode = code
            coding.confirmsHere = true
        } catch {
            guard mine == epoch else { return }
            if case .reauthRequired(let renewal)? = error as? SignInError {
                wantsConfirmation = true
                reauthentication = renewal
                problem = .signInAgain
            } else if let status = (error as? APIError)?.status, [403, 404, 405].contains(status) {
                coding.confirmsHere = false
            }
        }
    }

    private static let stillWaits = ComputerState.Problem.agents(
        "Your server still waits for a confirmation. Try again, or confirm this Mac in the browser.")

    private static let notAsked = ComputerState.Problem.agents(
        "Your server could not be asked. Try again, or confirm this Mac in the browser.")

    private func forgetConfirming() {
        codeGiven = nil
        wantsConfirmation = false
        confirmsWhenAsked = false
    }

    func confirmIfAsked() {
        guard confirmsWhenAsked, coding.confirmation == .waiting, coding.switching == nil, case .running = run else { return }
        confirmsWhenAsked = false
        confirmThisMac()
    }

    public func confirmThisMac() {
        guard coding.confirmation == .waiting, coding.switching == nil, case .running = run else { return }
        problem = nil
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            await takePairCode()
            guard mine == epoch else { return }
            guard pairCode != nil else {
                if !coding.confirmsHere, let page = codingState.confirmationURL {
                    env.openBrowser(page)
                } else if problem == nil {
                    problem = Self.notAsked
                }
                return
            }
            await halt()
            guard mine == epoch else { return }
            codeGiven = env.pacing.uptime()
            await resumeConnection()
            if mine == epoch { pairCode = nil }
        }
    }

    private static func pairOptions(_ o: ComputerCoding.Options) -> GalopinArguments.PairOptions {
        var out = GalopinArguments.PairOptions(agent: true, engine: o.engine)
        switch o.billing {
        case .defaultGroup: out.defaultGroup = true
        case .group(let name): out.group = name.trimmingCharacters(in: .whitespaces)
        }
        out.noTerminal = !o.terminals
        out.allowTerminal = o.terminals
        // A repository's slash commands can run shell snippets: that goes with terminals.
        out.noCommandShell = !o.terminals
        out.allowCommandShell = o.terminals
        out.allowProjectConfig = o.projectConfig
        out.workspaceRoots = o.anyFolder ? [] : o.folders
        out.allowEngineProviders = o.ownProviders
        out.noVibeSearch = o.engine == "vibe" && o.ownProviders && o.noVibeSearch
        return out
    }

    // MARK: The user's own Mistral plan

    static let planHeld = ComputerState.Problem.agents("Another app runs this connection. Stop it first, then change this.")

    /// Written into the policy: no sign-in, the same computer. galopin reads it at every start, but
    /// rewrites Vibe's config from it only when the server's models can be fetched then.
    public func setOwnPlan(_ on: Bool) {
        guard coding.ownPlan == !on else { return }
        changePlan(shown: { $0.ownPlan = on }, rewrite: true) {
            try AgentPolicy.setOwnPlan(directory: $0, on: on)
        }
    }

    /// Vibe's web search, while its own plan is used.
    public func setVibeSearch(_ on: Bool) {
        guard coding.ownPlan == true, coding.options.noVibeSearch == on else { return }
        // galopin turns it off at any start, and on only where it rewrites Vibe's config.
        changePlan(shown: { $0.options.noVibeSearch = !on }, rewrite: on) {
            try AgentPolicy.setVibeSearch(directory: $0, on: on)
        }
    }

    /// One change of the policy, with the connection stopped. `rewrite`: it holds only once galopin
    /// has written Vibe's config anew.
    private func changePlan(shown: (inout ComputerCoding) -> Void, rewrite: Bool,
                            write: @escaping @MainActor (_ directory: String) throws -> Void) {
        guard let record = connected, codingAgents, !changingPlan, coding.switching == nil else { return }
        // A policy from before an unproven change may still be put back.
        if record.proving != nil || record.switching != nil {
            problem = .agents("Your server hasn't confirmed the last change yet. Try again when this Mac is connected.")
            return changed()
        }
        // The other process keeps the settings it started with, whatever is written.
        if case .heldByAnother = run {
            problem = Self.planHeld
            return changed()
        }
        let unreadable = ComputerState.Problem.agents("The connection's settings on this Mac can't be read, so nothing was changed.")
        guard AgentPolicy.readable(directory: record.directory) else {
            problem = unreadable
            return changed()
        }
        problem = nil
        changingPlan = true
        shown(&coding)
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            let directory = record.directory
            await halt()
            guard mine == epoch else { return }
            let held = await heldElsewhere(directory)
            guard mine == epoch else { return }
            changingPlan = false
            guard connected?.directory == directory else { return }
            link.reset()
            if held {
                problem = Self.planHeld
            } else {
                do {
                    try write(directory)
                    if rewrite { update { $0.planPending = true } }
                } catch { problem = unreadable }
            }
            readCoding()
            await resumeConnection()
        }
    }

    /// Another galopin than this app's holds the pairing, ours having been stopped. One this app
    /// left running is ended.
    private func heldElsewhere(_ directory: String) async -> Bool {
        let file = directory + "/credentials.json"
        guard InstanceLock.holder(credentialsFile: file) != nil else { return false }
        let (processes, app, isMac) = (env.processes, env.appExecutable, env.isMac)
        let galopin = env.supportDirectory + "/bin/galopin"
        await orphans?.value
        let ended = await offMain {
            Self.endOwnOrphan(credentials: file, galopin: galopin, app: app, isMac: isMac, processes: processes)
        }
        return !ended && InstanceLock.holder(credentialsFile: file) != nil
    }

    /// A start that connected after fetching the models has written the plan.
    func settlePlan() {
        guard record?.planPending == true, link.isUp, !link.refreshSkipped else { return }
        update { $0.planPending = false }
    }

    public func restartConnection() {
        guard connected != nil else { return }
        problem = nil
        let signedIn = coding.restartForSignIn
        coding.restartForSignIn = false
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            await halt()
            guard mine == epoch else { return }
            // Without a sign-in galopin leaves the plan's models out: the start now is the one that
            // writes them. What the last connection said does not count for it.
            if signedIn {
                link.reset()
                update { $0.planPending = true }
            }
            await resumeConnection()
        }
    }

    func halt() async {
        poll?.cancel()
        retire()
        run = .off
        changed()
        await stopped()
    }

    /// One the user stopped stays stopped.
    private func resumeConnection() async {
        let mine = epoch
        await startIfWanted()
        guard mine == epoch else { return }
        await lookForSignIn()
        await readServer()
        watch()
    }

    var vibeProgram: String { env.supportDirectory + "/bin/galopin-vibe/venv/bin/vibe" }

    /// The app's copy of Vibe can be started for its sign-in.
    var hasVibeSignIn: Bool {
        FileManager.default.isExecutableFile(atPath: vibeProgram)
    }

    /// Only while the plan is on; only the keychain item's presence.
    func lookForSignIn() async {
        guard coding.ownPlan == true, let look = env.mistralSignIn else {
            coding.mistral = .unknown
            return
        }
        let mine = epoch
        let found = await offMain { look() }
        guard mine == epoch else { return }
        coding.mistral = found
        coding.canSignIn = hasVibeSignIn
        // Vibe remembers a missing sign-in until it is started again.
        if case .running = run, signInMissingAtStart, found == .found { coding.restartForSignIn = true }
        changed()
    }

    static let notPutBack = ComputerState.Problem.agents("The earlier connection could not be put back.")

    /// Back to the pairing from before a switch that was not finished. Only files: safe at quit.
    /// False when it could not: the pairing on disk must not be run then.
    @discardableResult
    func restorePairing(_ account: String) -> Bool {
        guard let record = choices.accounts[account], record.switching != nil else { return true }
        do {
            try PairingBackup.restore(record.directory)
        } catch {
            // Left as it is, to be tried again.
            problem = Self.notPutBack
            return false
        }
        choices.accounts[account]?.switching = nil
        choices.accounts[account]?.seen = PairingStamp.shape(record.directory)
        save()
        return true
    }

    // MARK: The server's word

    var awaitingAgents: Bool {
        guard let record = connected else { return false }
        if record.proving != nil { return true }
        return codingAgents && !record.off && (coding.confirmation == .unknown || coding.confirmation == .waiting)
    }

    /// Whether the server still waits for the user's confirmation, and whether a new pairing is
    /// this account's: the browser may have been signed in as someone else.
    func readConfirmation() async {
        let mine = epoch
        guard let api = account?.client, let record = connected, codingAgents || record.proving != nil else { return }
        let rows: [ComputerAgentRow]
        do {
            rows = try await pages { try await api.ownComputers(cursor: $0) }
        } catch {
            if mine == epoch {
                unprovenSince = nil
                note(error)
            }
            return
        }
        guard mine == epoch, connected?.directory == record.directory, let id = machineID else { return }
        let row = rows.first { $0.machineId == id }
        if !codingAgents {
            coding.confirmation = .unknown
        } else if row?.pending == true {
            coding.confirmation = .waiting
            // Long enough for the new connection to have shown its code.
            if let since = codeGiven, row?.online == true, env.pacing.uptime() - since > 15 {
                codeGiven = nil
                problem = Self.stillWaits
            }
            confirmIfAsked()
        } else if row?.agents?.used == true {
            coding.confirmation = .confirmed
            // However it was confirmed, nothing is left to say or to ask for.
            if problem == Self.stillWaits || problem == Self.notAsked { problem = nil }
            if wantsConfirmation, problem == .signInAgain, wanted.isEmpty, self.record?.foldersWaiting != true {
                problem = nil
                reauthentication = nil
            }
            forgetConfirming()
        } else {
            coding.confirmation = row?.agents?.switchable == true ? .switchedOff : .unknown
        }
        guard let proving = self.record?.proving else { return }
        // Online: an old row of the right account, offline, says nothing about the new pairing.
        let shown = row?.online == true && (proving == "on"
            ? row?.pending == true || row?.agents?.used == true || row?.agents?.switchable == true
            : row?.agents?.used != true)
        if shown {
            // Kept as not proven while the folders can't be put back: tried at the next look.
            do { try PairingBackup.returnShares(record.directory) } catch {
                problem = .agents("The shared folders could not be put back.")
                return
            }
            update { $0.proving = nil; $0.askBrowser = false }
            PairingBackup.discard(record.directory)
            unprovenSince = nil
            if proving == "off" {
                await readFolders()
            }
            return
        }
        guard case .running = run, link.isUp else {
            unprovenSince = nil
            return
        }
        let now = env.pacing.uptime()
        guard let since = unprovenSince else {
            unprovenSince = now
            return
        }
        guard now - since >= Self.missSpacing else { return }
        unprovenSince = nil
        poll?.cancel()
        retire()
        run = .off
        await stopped()
        guard mine == epoch, connected?.directory == record.directory else { return }
        browserChecked = false
        update { $0.proving = nil; $0.switching = proving; $0.askBrowser = true }
        if restorePairing(owner) {
            problem = .agents("Your server doesn't list this change for your account. The connection is as it was before.")
        }
        readPairing()
        readCoding()
        await startIfWanted()
    }
}
#endif
