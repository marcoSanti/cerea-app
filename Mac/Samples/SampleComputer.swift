#if DEBUG
import CereaCore
import Foundation

/// This computer in every state, for the pictures and for trying the screen without a server.
extension Samples {
    static var computer: ComputerState { computerState(.connected(.running(online: true))) }

    static func computerState(_ phase: ComputerState.Phase, problem: ComputerState.Problem? = nil) -> ComputerState {
        var state = ComputerState()
        state.phase = phase
        state.problem = problem
        guard case .connected = phase else { return state }
        state.name = "Ada's MacBook Pro"
        state.foldersOn = true
        state.folders = [
            ComputerState.Folder(path: "/Users/ada/Documents/Research notes", write: false, missing: false),
            ComputerState.Folder(path: "/Users/ada/Projects/launch", write: true, missing: false),
            ComputerState.Folder(path: "/Volumes/Archive/2025 reports", write: false, missing: true),
        ]
        state.connectors = [
            ComputerState.Connector(id: "git", name: "GitLab", summary: "Issues and merge requests", enabled: true, status: .ready),
            ComputerState.Connector(id: "cal", name: "Calendar", enabled: true, status: .signInNeeded),
            ComputerState.Connector(id: "db", name: "Lab database", enabled: false,
                                    status: .failed("It did not start. Check its command in the connectors file.")),
        ]
        state.coding = sampleCoding
        state.log = [
            "12:01:02 starting",
            "12:01:03 connected to chat.example.org",
            "12:01:05 connector gitlab ready",
            "12:01:05 connector calendar needs a sign-in",
        ]
        return state
    }

    static var sampleCoding: ComputerCoding {
        var coding = ComputerCoding()
        coding.allowed = true
        coding.changeable = true
        coding.confirmation = .unknown
        coding.engines = [
            ComputerCoding.Engine(id: "opencode", name: "opencode", installed: true, installable: false),
            ComputerCoding.Engine(id: "goose", name: "goose", installed: true, installable: true),
            ComputerCoding.Engine(id: "vibe", name: "Vibe", installed: false, installable: true,
                                  elsewhere: NSHomeDirectory() + "/.local/bin/vibe"),
        ]
        coding.tools = [
            ComputerCoding.Tool(id: "opencode", name: "opencode", installed: true, byDefault: false),
            ComputerCoding.Tool(id: "goose", name: "goose", installed: true, byDefault: false),
            ComputerCoding.Tool(id: "vibe", name: "Vibe", installed: false, byDefault: false),
            ComputerCoding.Tool(id: "claude", name: "Claude Code", installed: true, byDefault: false),
        ]
        coding.options.folders = ["/Users/ada/Projects/launch"]
        coding.shimDirectory = "/Users/ada/Library/Application Support/Cerea/computer/shims/galopin-shims"
        coding.confirmationURL = URL(string: "https://chat.example.org/code")
        return coding
    }

    /// Coding agents in every state.
    static var codingStates: [(String, ComputerState)] {
        func state(agents: Bool, _ change: (inout ComputerCoding) -> Void = { _ in }) -> ComputerState {
            var out = computerState(.connected(.running(online: true)))
            out.folders = []
            out.connectors = []
            out.log = []
            out.codingAgents = agents
            change(&out.coding)
            return out
        }
        var failed = state(agents: false)
        failed.problem = .agents("opencode is not installed on this Mac. Install it first, or choose another engine.")
        return [
            ("off", state(agents: false)),
            ("not-available", state(agents: false) { $0.allowed = false }),
            ("installing", state(agents: false) { $0.switching = .installing(engine: "goose", line: "Installing goose 1.9.0 (this can take a few minutes)…") }),
            ("signing-in", state(agents: false) { $0.switching = .signingIn }),
            ("waiting", state(agents: true) { $0.confirmation = .waiting }),
            ("confirmed", state(agents: true) { $0.confirmation = .confirmed }),
            ("switched-off", state(agents: true) { $0.confirmation = .switchedOff }),
            ("another-app", state(agents: true) { $0.confirmation = .confirmed; $0.changeable = false }),
            ("failed", failed),
        ]
    }

    /// An engine being installed, and one that could not be.
    static var engineStates: [(String, ComputerState)] {
        var installing = codingStates[0].1
        installing.coding.engines[2].working = "Installing Mistral Vibe 2.3.0 (this can take a few minutes)…"
        var failed = codingStates[0].1
        failed.problem = .engine("Vibe could not be installed. Mistral Vibe needs the program uv. Install it from docs.astral.sh/uv, then try again.")
        return [("installing", installing), ("failed", failed)]
    }

    /// Vibe's own Mistral plan in the section, and the form's choices for it.
    static var planStates: [(String, ComputerState)] {
        var signedIn = codingStates[5].1
        signedIn.coding.engines = []
        signedIn.coding.ownPlan = true
        signedIn.coding.canSignIn = true
        signedIn.coding.mistral = .found
        var signedOut = signedIn
        signedOut.coding.mistral = .notFound
        var restart = signedIn
        restart.coding.restartForSignIn = true
        return [("signed-in", signedIn), ("signed-out", signedOut), ("restart", restart)]
    }

    /// The coding tools, one of them set up to always use Cerea.
    static var toolStates: [(String, ComputerState)] {
        var plain = codingStates[5].1
        plain.coding.engines = []
        var always = plain
        always.coding.tools[3].byDefault = true
        return [("plain", plain), ("always", always)]
    }

    /// The question about an old background service, and about the retired connector app.
    static var leftoverStates: [(String, ComputerState)] {
        [("service", ComputerState.Leftovers(service: true, connector: false)),
         ("connector", ComputerState.Leftovers(service: true, connector: true))].map { name, found in
            var state = codingStates[0].1
            state.leftovers = found
            state.version = "0.69.0"
            return (name, state)
        }
    }

    static var computerStates: [(String, ComputerState)] {
        var empty = computerState(.connected(.running(online: true)))
        empty.folders = []
        empty.connectors = []
        empty.foldersOn = false
        var agents = computerState(.connected(.running(online: true)))
        agents.codingAgents = true
        var busy = computerState(.notConnected(existing: nil))
        busy.busy = true
        var foldersOff = computerState(.connected(.running(online: true)))
        foldersOff.foldersOn = false
        var connectorSigningIn = computerState(.connected(.running(online: true)))
        connectorSigningIn.connectors[1].status = .signingIn
        var installFirst = computerState(.notConnected(existing: ComputerState.ExistingPairing(codingAgents: true, inUse: true,
                                                                                                engine: "vibe")))
        installFirst.busy = false
        var installingFirst = installFirst
        installingFirst.busy = true
        installingFirst.takeOverInstall = ComputerState.TakeOverInstall(
            engine: "vibe", line: "Installing Mistral Vibe 2.3.0 (this can take a few minutes)…")
        var twice = computerState(.connected(.running(online: true)))
        twice.listedTwice = ComputerState.ListedTwice(other: ComputerState.ExistingPairing(codingAgents: true, inUse: true))
        var twiceLater = twice
        twiceLater.listedTwice?.later = true
        return [
            ("listed-twice", twice),
            ("listed-twice-later", twiceLater),
            ("existing-needs-engine", installFirst),
            ("existing-installing", installingFirst),
            ("checking", computerState(.checking)),
            ("checking-offline", computerState(.checking, problem: .offline)),
            ("unavailable", computerState(.unavailable)),
            ("not-allowed", computerState(.notAllowed)),
            ("not-connected", computerState(.notConnected(existing: nil))),
            ("connecting", busy),
            ("existing", computerState(.notConnected(existing: ComputerState.ExistingPairing(codingAgents: false, inUse: false)))),
            ("existing-in-use", computerState(.notConnected(existing: ComputerState.ExistingPairing(codingAgents: true, inUse: true)))),
            ("signing-in", computerState(.signingIn)),
            ("connected", computerState(.connected(.running(online: true)))),
            ("waiting", computerState(.connected(.running(online: false)))),
            ("starting", computerState(.connected(.starting))),
            ("stopped", computerState(.connected(.off))),
            ("held", computerState(.connected(.heldByAnother(pid: 4321)))),
            ("failed", computerState(.connected(.failed("error: listen: address already in use")))),
            ("empty", empty),
            ("coding-agents", agents),
            ("offline", computerState(.connected(.running(online: false)), problem: .offline)),
            ("sign-in-again", computerState(.connected(.running(online: true)), problem: .signInAgain)),
            ("removed", computerState(.notConnected(existing: nil), problem: .removed)),
            ("other-account", computerState(.notConnected(existing: nil), problem: .otherAccount)),
            ("folders-off", foldersOff),
            ("connector-signing-in", connectorSigningIn),
            ("pairing-failed", computerState(.notConnected(existing: nil), problem: .pairingFailed("The sign-in was not completed."))),
        ]
    }
}

/// The screen's actions on sample data.
extension SampleDriver: ComputerActions {
    func refresh() {}
    func connect() { store.computer = Samples.computerState(.signingIn) }
    func cancelConnect() { store.computer = Samples.computerState(.notConnected(existing: nil)) }
    func takeOver(stopOther: Bool) { store.computer = Samples.computer }
    func keepThisConnection() { store.computer.listedTwice = nil }
    func useOtherConnection() { store.computer.listedTwice = nil }
    func keepBothForNow() { store.computer.listedTwice?.later = true }
    func start() { store.computer.phase = .connected(.running(online: true)) }
    func stop() { store.computer.phase = .connected(.off) }
    func disconnect() { store.computer = Samples.computerState(.notConnected(existing: nil)) }

    func addFolder(_ path: String, write: Bool) {
        guard !store.computer.folders.contains(where: { $0.path == path }) else { return }
        if store.computer.folders.isEmpty { store.computer.foldersOn = true }
        store.computer.folders.append(ComputerState.Folder(path: path, write: write, missing: false))
    }

    func setFolder(_ path: String, write: Bool) {
        if let i = store.computer.folders.firstIndex(where: { $0.path == path }) { store.computer.folders[i].write = write }
    }

    func removeFolder(_ path: String) { store.computer.folders.removeAll { $0.path == path } }
    func setFoldersOn(_ on: Bool) { store.computer.foldersOn = on }

    func setConnector(_ id: String, enabled: Bool) {
        if let i = store.computer.connectors.firstIndex(where: { $0.id == id }) { store.computer.connectors[i].enabled = enabled }
    }

    func signInConnector(_ id: String) {
        if let i = store.computer.connectors.firstIndex(where: { $0.id == id }) { store.computer.connectors[i].status = .ready }
    }

    func cancelConnectorSignIn(_ id: String) {
        if let i = store.computer.connectors.firstIndex(where: { $0.id == id }) { store.computer.connectors[i].status = .signInNeeded }
    }

    func connectorsFile() -> String? { nil }

    func enableAgents(_ options: ComputerCoding.Options) {
        store.computer.codingAgents = true
        store.computer.coding.confirmation = .waiting
    }

    func disableAgents() { store.computer.codingAgents = false }
    func confirmBrowserSignIn() { store.computer.coding.signInFirst = nil }
    func cancelAgents() { store.computer.coding.switching = nil }
    func installEngine(_ id: String) {
        if let i = store.computer.coding.engines.firstIndex(where: { $0.id == id }) { store.computer.coding.engines[i].installed = true }
    }
    func launchTool(_ id: String, folder: String) {}
    func setOwnPlan(_ on: Bool) { store.computer.coding.ownPlan = on }
    func setVibeSearch(_ on: Bool) { store.computer.coding.options.noVibeSearch = !on }
    func restartConnection() { store.computer.coding.restartForSignIn = false }
    func signInToMistral() {}
    func answerLeftovers(remove: Bool) { store.computer.leftovers = nil }
    func setToolDefault(_ id: String, _ on: Bool) {
        if let i = store.computer.coding.tools.firstIndex(where: { $0.id == id }) { store.computer.coding.tools[i].byDefault = on }
    }

    func stopEngineInstall() {
        for i in store.computer.coding.engines.indices { store.computer.coding.engines[i].working = nil }
    }
    func dismissProblem() { store.computer.problem = nil }
}
#endif
