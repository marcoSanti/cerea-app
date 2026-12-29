#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Coding agents, engines and coding tools, with the stand-ins of `ComputerEngineTests`.
extension ComputerEngineTests {
    private var credentialsFile: String { own + "/credentials.json" }
    private var runsAgents: Bool { exists(credentialsFile) && !read(credentialsFile).contains("connectors") }

    /// The account may use coding agents, and opencode is installed.
    private func codingWorld(opencode: Bool = true) throws {
        fake.set { $0.meExtra = #"{"user":{"id":"u1","name":"Ada"},"features":{"localConnectors":true,"agents":true}}"# }
        try FileManager.default.createDirectory(atPath: home + "/code", withIntermediateDirectories: true)
        if opencode { try write("#!/bin/sh\n", to: home + "/.opencode/bin/opencode", mode: 0o700) }
    }

    /// The machine's usual programs are not looked at: only those of the test's home.
    private func codingEnvironment(signsIn: Bool = true) -> ComputerEnvironment {
        var env = environment(signsIn: signsIn)
        env.toolDirectories = [home + "/.opencode/bin", home + "/tools"]
        return env
    }

    private var options: ComputerCoding.Options {
        var o = ComputerCoding.Options()
        o.folders = [home + "/code"]
        return o
    }

    private func row(pending: Bool, used: Bool, switchable: Bool = false) {
        server.set { $0.agents["c1"] = (pending, used, switchable) }
    }

    private func switchedOn(_ env: ComputerEnvironment? = nil) async throws -> ComputerEngine {
        let e = await connected(env ?? codingEnvironment())
        await until("the first start is written") { starts.count >= 1 }
        row(pending: true, used: true)
        e.enableAgents(options)
        await until("switched on") { e.state.codingAgents && e.state.coding.confirmation == .waiting && !e.state.busy
            && e.state.coding.switching == nil && e.state.phase == online }
        return e
    }

    func testSwitchingCodingAgentsOnConnectsAgainAndWaitsForTheConfirmation() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        XCTAssertEqual(e.state.coding.allowed, true)
        XCTAssertFalse(e.state.coding.options.anyFolder, "everything is never the starting choice")
        XCTAssertEqual(e.state.coding.options.folders, [])
        // Without a folder there is nothing to switch on.
        e.enableAgents(ComputerCoding.Options())
        XCTAssertNil(e.state.coding.switching)
        row(pending: true, used: true)
        e.enableAgents(options)
        await until("waiting") { e.state.coding.confirmation == .waiting && e.state.coding.switching == nil && !e.state.busy }
        XCTAssertTrue(e.state.codingAgents)
        XCTAssertEqual(enrolls.count, 2)
        for flag in ["--yes", "--engine opencode", "--default-group", "--allow-file-write", "--allow-terminal", "--allow-command-shell",
                     "--workspace-root \(home)/code", "--creds \(credentialsFile)", "--loopback"] {
            XCTAssertTrue(enrolls[1].contains(flag), "\(flag): \(enrolls[1])")
        }
        XCTAssertFalse(enrolls[1].contains("--connectors-only"))
        XCTAssertFalse(enrolls[1].contains("--no-terminal"))
        XCTAssertEqual(e.state.coding.confirmationURL?.absoluteString, fake.address.appendingPathComponent("code").absoluteString)
        await until("one galopin") { alive.count == 1 }
        await until("the copy is gone") { !exists(own + "/before-switch") }
        // Confirmed in the web interface.
        row(pending: false, used: true)
        e.computerFeed()
        await until("confirmed") { e.state.coding.confirmation == .confirmed }
        // Switched off for this computer on the server.
        row(pending: false, used: false, switchable: true)
        e.computerFeed()
        await until("switched off there") { e.state.coding.confirmation == .switchedOff }
    }

    /// How each galopin was started: its arguments and the code it was given.
    /// A start is written by the program itself, which can be after the app counts it as running.
    private var starts: [String] { read(dir + "/codes").split(separator: "\n").map(String.init) }

    func testSwitchingOnHereConfirmsWithACodeOnlyTheFirstStartGets() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-1" }
        let e = await connected(codingEnvironment())
        await until("the first start is written") { starts.count >= 1 }
        XCTAssertEqual(server.codesAsked, 0, "connectors only: no code")
        row(pending: false, used: true)
        e.enableAgents(options)
        await until("on") { e.state.coding.confirmation == .confirmed && e.state.coding.switching == nil && !e.state.busy && e.state.phase == online }
        await until("both starts are written") { starts.count >= 2 }
        XCTAssertEqual(starts, ["run --creds \(credentialsFile)|", "run --creds \(credentialsFile)|once-1"])
        XCTAssertFalse(e.state.log.joined().contains("once-1"))
        XCTAssertFalse(read(support + "/this-computer.json").contains("once-1"))
        // galopin ends by itself and is started again: without it.
        kill(try XCTUnwrap(runs.last), SIGKILL)
        await until("started again") { starts.count == 3 }
        XCTAssertEqual(starts.last?.hasSuffix("|"), true)
        e.restartConnection()
        await until("restarted") { starts.count == 4 && e.state.phase == online && !e.state.busy }
        XCTAssertEqual(starts.last?.hasSuffix("|"), true)
        XCTAssertEqual(server.codesAsked, 1)
        // Off again asks for none.
        row(pending: false, used: false)
        e.disableAgents()
        await until("off") { !e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy && e.state.phase == online }
        XCTAssertEqual(server.codesAsked, 1)
    }

    func testAWaitingMacIsConfirmedHereWithoutPairingAgain() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-2"; $0.pairStatus = 500 }
        let e = try await switchedOn()
        XCTAssertTrue(e.state.coding.confirmsHere)
        await until("the starts are written") { starts.count >= 2 }
        let enrolled = enrolls.count, started = starts.count, asked = server.codesAsked
        // The server does not answer: said, and the connection stays up.
        e.confirmThisMac()
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(server.codesAsked, asked + 1)
        XCTAssertEqual(starts.count, started)
        server.set { $0.pairStatus = 200; $0.agents["c1"] = (false, true, false) }
        e.confirmThisMac()
        await until("confirmed") { e.state.coding.confirmation == .confirmed && e.state.phase == online && !e.state.busy }
        XCTAssertNil(e.state.problem)
        await until("the start is written") { starts.count > started }
        XCTAssertEqual(starts.count, started + 1)
        XCTAssertEqual(starts.last?.hasSuffix("|once-2"), true)
        XCTAssertEqual(enrolls.count, enrolled)
        // Confirmed: nothing to do.
        e.confirmThisMac()
        XCTAssertFalse(e.state.busy)
        XCTAssertEqual(server.codesAsked, asked + 2)
    }

    func testConfirmingInTheBrowserAfterTheServerDidNotAnswerClearsTheMessage() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-7"; $0.pairStatus = 500 }
        let e = try await switchedOn()
        e.confirmThisMac()
        await until("said") { e.state.problem != nil && !e.state.busy }
        row(pending: false, used: true)
        e.computerFeed()
        await until("confirmed") { e.state.coding.confirmation == .confirmed }
        XCTAssertNil(e.state.problem)
    }

    func testAServerWithoutCodesIsConfirmedInTheBrowser() async throws {
        try codingWorld()
        let e = try await switchedOn()
        XCTAssertFalse(e.state.coding.confirmsHere)
        XCTAssertNil(e.state.problem)
        await until("the starts are written") { starts.count >= 2 }
        let page = try XCTUnwrap(e.state.coding.confirmationURL), started = starts.count
        e.confirmThisMac()
        await until("opened") { opened.last == page && !e.state.busy }
        XCTAssertEqual(starts.count, started)
    }

    func testConfirmingWaitsForARecentSignIn() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-3"; $0.reauth = true }
        let e = try await switchedOn()
        XCTAssertEqual(e.state.problem, .signInAgain)
        XCTAssertNotNil(e.reauthentication)
        await until("the starts are written") { starts.count >= 2 }
        XCTAssertEqual(starts.last?.hasSuffix("|"), true)
        server.set { $0.reauth = false; $0.agents["c1"] = (false, true, false) }
        e.signedInAgain()
        await until("confirmed") { e.state.coding.confirmation == .confirmed && e.state.phase == online && !e.state.busy }
        await until("the start with the code is written") { starts.count >= 3 }
        XCTAssertEqual(starts.last?.hasSuffix("|once-3"), true)
        XCTAssertNil(e.reauthentication)
    }

    func testACodeTheServerDidNotTakeIsSaid() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-4" }
        let e = try await switchedOn()
        await until("the starts are written") { starts.count >= 2 }
        let started = starts.count
        e.confirmThisMac()
        await until("started again") { self.starts.count == started + 1 && e.state.phase == online && !e.state.busy }
        XCTAssertNil(e.state.problem)
        uptime.advance(16)
        await until("said") { e.state.problem != nil }
        guard case .agents(let why) = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertTrue(why.contains("still waits"), why)
        XCTAssertEqual(e.state.coding.confirmation, .waiting)
        // Confirmed in the browser, as it says: the message goes.
        row(pending: false, used: true)
        e.computerFeed()
        await until("confirmed") { e.state.coding.confirmation == .confirmed }
        XCTAssertNil(e.state.problem)
    }

    func testConfirmingInTheBrowserInsteadOfSigningInAgainClearsTheQuestion() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-6"; $0.reauth = true }
        let e = try await switchedOn()
        XCTAssertEqual(e.state.problem, .signInAgain)
        row(pending: false, used: true)
        e.computerFeed()
        await until("confirmed") { e.state.coding.confirmation == .confirmed }
        XCTAssertNil(e.state.problem)
        XCTAssertNil(e.reauthentication)
    }

    func testASignInMadeBeforeTheServerSaidItWaitsStillConfirms() async throws {
        try codingWorld()
        server.set { $0.pairCode = "once-5"; $0.reauth = true }
        let e = try await switchedOn()
        e.coding.confirmation = .unknown
        server.set { $0.reauth = false }
        await until("the starts are written") { starts.count >= 2 }
        let started = starts.count
        e.signedInAgain()
        await until("started with the code") { self.starts.count == started + 1 && !e.state.busy }
        XCTAssertEqual(starts.last?.hasSuffix("|once-5"), true)
    }

    func testSwitchingOnIsRefusedWithoutAnEngineAndNothingChanges() async throws {
        try codingWorld(opencode: false)
        let e = await connected(codingEnvironment())
        XCTAssertEqual(e.state.coding.engines.map(\.installed), [false, false, false])
        e.enableAgents(options)
        await until("refused") { e.state.problem != nil && !e.state.busy }
        guard case .agents(let why) = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertTrue(why.contains("opencode is not installed"), why)
        XCTAssertEqual(enrolls.count, 1)
        XCTAssertEqual(e.state.phase, online)
        XCTAssertNil(e.state.coding.switching)
    }

    func testAFailedSwitchPutsTheConnectionBack() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        let before = read(credentialsFile)
        try write("", to: dir + "/enrollfails")
        e.enableAgents(options)
        await until("failed") { e.state.problem != nil && !e.state.busy && e.state.phase == online }
        XCTAssertEqual(e.state.problem, .agents("model discovery failed"))
        XCTAssertFalse(e.state.codingAgents)
        XCTAssertEqual(read(credentialsFile), before)
        XCTAssertFalse(exists(own + "/before-switch"))
        await until("one galopin") { alive.count == 1 }
    }

    func testCancellingASwitchAtTheSignInKeepsTheConnection() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        let before = read(credentialsFile)
        try FileManager.default.removeItem(atPath: dir + "/signed")
        // The browser stays open: the sign-in is not made.
        var env = codingEnvironment(signsIn: false)
        env.toolDirectories = [home + "/.opencode/bin"]
        e.shutdown()
        let again = engine(env)
        await until("online") { again.state.phase == online && !again.state.busy }
        again.enableAgents(options)
        await until("signing in") { again.state.coding.switching == .signingIn && opened.count == 2 }
        again.cancelAgents()
        await until("cancelled") { again.state.coding.switching == nil && !again.state.busy && again.state.phase == online }
        XCTAssertNil(again.state.problem)
        XCTAssertFalse(again.state.codingAgents)
        XCTAssertEqual(read(credentialsFile), before)
        await until("one galopin") { alive.count == 1 }
    }

    func testQuittingWhileASwitchIsBeingSavedPutsTheConnectionBack() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        let before = read(credentialsFile)
        try write("", to: dir + "/linger")
        e.enableAgents(options)
        await until("saved") { runsAgents }
        await e.shutdownInBackground()
        XCTAssertEqual(read(credentialsFile), before)
        XCTAssertFalse(exists(own + "/policy.json"), "there was none before")
        XCTAssertEqual(alive, [])
    }

    func testASwitchTheAppDidNotFinishIsPutBackAtTheNextLaunch() async throws {
        try codingWorld()
        let first = await connected(codingEnvironment())
        let before = read(credentialsFile)
        first.shutdown()
        // As a crash leaves it: the copy, the note of the switch, and half of the new pairing.
        try PairingBackup.save(own)
        var choices = ComputerChoices.read(support)
        choices.accounts["s\nu1"]?.switching = "on"
        try choices.write(support)
        try write(read(dir + "/agentcreds.json"), to: credentialsFile)
        let e = engine(codingEnvironment())
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(read(credentialsFile), before)
        XCTAssertFalse(e.state.codingAgents)
        XCTAssertNil(ComputerChoices.read(support).accounts["s\nu1"]?.switching)
    }

    func testAPairingThatCannotBePutBackIsNotRun() async throws {
        try codingWorld()
        let first = await connected(codingEnvironment())
        let before = read(credentialsFile)
        first.shutdown()
        try PairingBackup.save(own)
        var choices = ComputerChoices.read(support)
        choices.accounts["s\nu1"]?.switching = "on"
        try choices.write(support)
        try write(read(dir + "/agentcreds.json"), to: credentialsFile)
        // The copy can't be read.
        let copy = own + "/before-switch/credentials.json"
        try FileManager.default.removeItem(atPath: copy)
        try FileManager.default.createDirectory(atPath: copy, withIntermediateDirectories: false)
        let e = engine(codingEnvironment())
        let notPutBack = ComputerState.Problem.agents("The earlier connection could not be put back.")
        await until("said") { e.state.problem == notPutBack && !e.state.busy }
        e.start()
        e.addFolder(home + "/code", write: false)
        e.enableAgents(options)
        XCTAssertNil(e.state.coding.switching)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(alive, [])
        XCTAssertEqual(e.state.phase, .connected(.off))
        // Readable again: put back at the next try, and run.
        try FileManager.default.removeItem(atPath: copy)
        try write(before, to: copy)
        e.start()
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(read(credentialsFile), before)
        XCTAssertNil(e.state.problem)
    }

    func testSwitchingOffKeepsTheSameComputer() async throws {
        try codingWorld()
        let e = try await switchedOn()
        row(pending: false, used: false)
        e.disableAgents()
        await until("off") { !e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy && e.state.phase == online }
        XCTAssertTrue(enrolls.last?.contains("--connectors-only") == true)
        XCTAssertEqual(Pairing.machineID(credentialsFile: credentialsFile), Self.machine)
        await until("proven") { ComputerChoices.read(support).accounts["s\nu1"]?.proving == nil }
        XCTAssertEqual(server.removed, [])
        XCTAssertNil(e.state.problem)
    }

    func testASignInForAnotherAccountIsUndone() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        let before = read(credentialsFile)
        // The list of this account goes on saying the computer has no coding agents.
        row(pending: false, used: false)
        e.enableAgents(options)
        await until("waiting for the server") { e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy
            && e.state.phase == online }
        try await look(e)
        uptime.advance(ComputerEngine.missSpacing + 1)
        e.computerFeed()
        await until("put back") { !e.state.codingAgents && e.state.phase == online && e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(read(credentialsFile), before)
        // A browser still signed in as the other account would need no confirmation now.
        XCTAssertEqual(e.state.coding.signInFirst, "Ada")
        let enrolled = enrolls.count
        e.enableAgents(options)
        XCTAssertNil(e.state.coding.switching)
        XCTAssertEqual(e.state.problem, .agents("Sign in to Cerea in your browser as Ada first."))
        XCTAssertEqual(enrolls.count, enrolled)
        XCTAssertEqual(ComputerChoices.read(support).accounts["s\nu1"]?.askBrowser, true)
        e.confirmBrowserSignIn()
        XCTAssertNil(e.state.coding.signInFirst)
        row(pending: true, used: true)
        e.enableAgents(options)
        await until("on") { e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy }
        await until("proven") { ComputerChoices.read(support).accounts["s\nu1"]?.proving == nil }
        XCTAssertEqual(ComputerChoices.read(support).accounts["s\nu1"]?.askBrowser, false)
    }

    func testAnOfflineRowDoesNotProveAPairingSwitchedOn() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        // Left from before, on the right account, while the browser signed in as someone else.
        row(pending: false, used: false, switchable: true)
        server.set { $0.offline = ["c1"] }
        e.enableAgents(options)
        await until("on") { e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy }
        try await look(e)
        XCTAssertEqual(ComputerChoices.read(support).accounts["s\nu1"]?.proving, "on")
        server.set { $0.offline = [] }
        try await look(e)
        await until("proven") { ComputerChoices.read(support).accounts["s\nu1"]?.proving == nil }
    }

    func testAPairingSwitchedOnSharesNoFolderUntilItIsProven() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        try write(shared, to: shares)
        row(pending: false, used: false)
        e.enableAgents(options)
        await until("on") { e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy }
        XCTAssertFalse(exists(shares), "the new pairing may be another account's")
        row(pending: true, used: true)
        try await look(e)
        await until("proven") { exists(shares) }
        XCTAssertEqual(read(shares), shared)
    }

    func testAConnectionOfAnotherAppIsNotMadeAgain() async throws {
        try codingWorld()
        try write(credentials(origin), to: defaultDirectory + "/credentials.json")
        try write(Self.machine, to: defaultDirectory + "/machine-id")
        let e = engine(codingEnvironment())
        await until("offered") { e.state.phase == .notConnected(existing: .init(codingAgents: false, inUse: false)) }
        e.takeOver(stopOther: false)
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertFalse(e.state.coding.changeable)
        e.enableAgents(options)
        XCTAssertNil(e.state.coding.switching)
        XCTAssertEqual(enrolls, [])
    }

    func testAPolicyKeepsWhatTheFormDoesNotShow() throws {
        try write(#"{"files":"off","fileWrite":"denied","projectConfig":"allowed","workspaceRoots":["/a"],"permission":{"deny":["web"]},"terminal":"denied"}"#,
                  to: own + "/policy.json")
        let read = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertEqual(read.folders, ["/a"])
        XCTAssertFalse(read.terminals)
        var chosen = read
        chosen.projectConfig = false
        chosen.anyFolder = true
        try AgentPolicy.align(directory: own, with: chosen)
        let text = try String(contentsOfFile: own + "/policy.json", encoding: .utf8)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["files"] as? String, "read")
        XCTAssertEqual(object["fileWrite"] as? String, "allowed")
        XCTAssertEqual(object["projectConfig"] as? String, "denied")
        XCTAssertEqual(object["workspaceRoots"] as? [String], [])
        XCTAssertEqual((object["permission"] as? [String: Any])?["deny"] as? [String], ["web"])
        XCTAssertEqual(object["terminal"] as? String, "denied")
    }

    private func engineState(_ e: ComputerEngine, _ id: String) -> ComputerCoding.Engine? {
        e.state.coding.engines.first { $0.id == id }
    }

    func testAnEngineIsInstalledWithItsProgressAndCanBeStopped() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        XCTAssertEqual(engineState(e, "goose")?.installed, false)
        try write("", to: dir + "/slowengine")
        e.installEngine("goose")
        await until("its line") { engineState(e, "goose")?.working?.hasPrefix("Installing goose") == true }
        XCTAssertEqual(e.state.phase, online, "the connection goes on")
        e.stopEngineInstall()
        await until("stopped") { engineState(e, "goose")?.working == nil && e.engineInstall == nil }
        XCTAssertNil(e.state.problem, "stopping is not a failure")
        XCTAssertEqual(engineState(e, "goose")?.installed, false)
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        e.installEngine("goose")
        await until("installed") { engineState(e, "goose")?.installed == true && engineState(e, "goose")?.working == nil }
        XCTAssertEqual(engineState(e, "goose")?.note, "Installed goose 1.0.")
    }

    func testAVibeOfTheUsersOwnIsNamedButNotTakenForCereas() async throws {
        try codingWorld()
        try write("#!/bin/sh\n", to: home + "/tools/vibe", mode: 0o755)
        let e = await connected(codingEnvironment())
        XCTAssertEqual(engineState(e, "vibe")?.installed, false)
        XCTAssertEqual(engineState(e, "vibe")?.elsewhere, home + "/tools/vibe")
        XCTAssertNil(engineState(e, "goose")?.elsewhere)
        e.installEngine("vibe")
        await until("installed") { engineState(e, "vibe")?.installed == true && engineState(e, "vibe")?.working == nil }
        XCTAssertNil(engineState(e, "vibe")?.elsewhere)
    }

    func testAnInstallThatFailsSaysWhy() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        try write("", to: dir + "/nouv")
        e.installEngine("vibe")
        await until("failed") { e.state.problem != nil }
        XCTAssertEqual(e.state.problem, .engine("Vibe could not be installed. Mistral Vibe needs the program uv. "
            + "Install it from docs.astral.sh/uv, then try again."))
        XCTAssertEqual(engineState(e, "vibe")?.installed, false)
        // Only what galopin installs.
        e.installEngine("opencode")
        XCTAssertNil(e.engineInstall)
    }

    func testSwitchingOnInstallsTheEngineFirstAndCancelLeavesTheConnection() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        let before = read(credentialsFile)
        let running = alive
        try write("", to: dir + "/slowengine")
        var chosen = options
        chosen.engine = "goose"
        e.enableAgents(chosen)
        await until("installing") {
            if case .installing(_, let line) = e.state.coding.switching { return line.hasPrefix("Installing goose") }
            return false
        }
        e.cancelAgents()
        await until("cancelled") { e.state.coding.switching == nil && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertEqual(read(credentialsFile), before)
        XCTAssertEqual(alive, running, "galopin was not touched")
        XCTAssertEqual(enrolls.count, 1)
    }

    private var installs: [Int32] { read(dir + "/installs").split(separator: "\n").compactMap { Int32($0) } }

    /// An install that ignores the first signal and takes seconds to be ended.
    private func stubbornInstall() async throws -> ComputerEngine {
        try codingWorld()
        let e = await connected(codingEnvironment())
        try write("", to: dir + "/slowengine")
        try write("", to: dir + "/stubborn")
        e.installEngine("goose")
        await until("installing") { engineState(e, "goose")?.working?.hasPrefix("Installing goose") == true }
        return e
    }

    func testStoppingAnInstallDoesNotHoldUpTheMainThreadAndIsNoFailure() async throws {
        let e = try await stubbornInstall()
        let start = Date()
        e.stopEngineInstall()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        await until("stopped") { engineState(e, "goose")?.working == nil && installs.allSatisfy(ended) }
        XCTAssertNil(e.state.problem)
    }

    func testQuittingStillEndsAnInstall() async throws {
        let e = try await stubbornInstall()
        e.shutdown()
        XCTAssertEqual(installs.filter { !ended($0) }, [])
    }

    func testCodingAgentsAreNotSwitchedOnWhileAnEngineIsInstalled() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        try write("", to: dir + "/slowengine")
        e.installEngine("goose")
        await until("installing") { engineState(e, "goose")?.working != nil }
        let running = alive
        e.enableAgents(options)
        XCTAssertNil(e.state.coding.switching)
        XCTAssertEqual(e.state.problem, .agents("An engine is being installed. Turn coding agents on when it is done."))
        XCTAssertEqual(alive, running)
        e.stopEngineInstall()
    }

    private var shares: String { own + "/files.json" }
    private var shared: String { #"{"folders":[{"path":"/shared","write":true}]}"# }

    /// Switched off, but the server still shows the agents: the new pairing is not proven.
    private func unprovenOff() async throws -> ComputerEngine {
        try codingWorld()
        try write("#!/bin/sh\n", to: home + "/tools/claude", mode: 0o700)
        let e = try await switchedOn()
        try write(shared, to: shares)
        row(pending: false, used: true)
        e.disableAgents()
        await until("switched") { !e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy }
        return e
    }

    func testUntilAPairingMadeAgainIsProvenNothingIsShared() async throws {
        let e = try await unprovenOff()
        XCTAssertFalse(exists(shares), "the new pairing may be another account's")
        XCTAssertTrue(e.state.foldersHeld, "the empty list is not a loss")
        let folder = home + "/code"
        e.addFolder(folder, write: true)
        XCTAssertEqual(e.state.problem, .folder("Your server hasn't confirmed the last change yet. Try again when this Mac is connected."))
        let enrolled = enrolls.count
        e.enableAgents(options)
        XCTAssertNil(e.state.coding.switching)
        XCTAssertEqual(e.state.problem, .agents("Your server hasn't confirmed the last change yet. Try again when this Mac is connected."))
        XCTAssertEqual(enrolls.count, enrolled)
        row(pending: false, used: false)
        try await look(e)
        await until("proven") { exists(shares) && !e.state.foldersHeld }
        XCTAssertEqual(read(shares), shared)
        XCTAssertFalse(e.state.foldersHeld)
        XCTAssertFalse(exists(own + "/before-switch"))
    }

    func testConnectingAgainWhileASwitchIsUnprovenKeepsTheSharedFolders() async throws {
        let e = try await unprovenOff()
        XCTAssertFalse(exists(shares))
        // The pairing is gone (set aside or damaged) before the server has confirmed it.
        e.shutdown()
        try FileManager.default.removeItem(atPath: credentialsFile)
        let again = engine(codingEnvironment())
        await until("not connected") { again.state.phase == .notConnected(existing: nil) && !again.state.busy }
        again.connect()
        await until("connected") { again.state.phase == online && !again.state.busy }
        XCTAssertEqual(read(shares), shared)
    }

    func testACopyForAnotherSwitchKeepsFoldersStillHeld() throws {
        try write(credentials(origin), to: credentialsFile)
        try write(shared, to: shares)
        try PairingBackup.save(own)
        try PairingBackup.holdShares(own)
        try PairingBackup.save(own)
        XCTAssertEqual(read(shares), shared)
    }

    func testAChangeTheServerNeverShowsPutsTheFoldersBack() async throws {
        let e = try await unprovenOff()
        try await look(e)
        uptime.advance(61)
        try await look(e)
        await until("put back") { e.state.codingAgents && !e.state.busy }
        XCTAssertEqual(read(shares), shared)
    }

    func testAFailedTurnOffKeepsTheFolders() async throws {
        try codingWorld()
        let e = try await switchedOn()
        try write(shared, to: shares)
        try write("", to: dir + "/enrollfails")
        e.disableAgents()
        await until("failed") { e.state.problem != nil && e.state.coding.switching == nil && !e.state.busy }
        XCTAssertTrue(e.state.codingAgents)
        XCTAssertEqual(read(shares), shared)
    }

    func testTerminalsOffAlsoRefusesShellInSlashCommands() async throws {
        try codingWorld()
        let e = await connected(codingEnvironment())
        row(pending: true, used: true)
        var chosen = options
        chosen.terminals = false
        e.enableAgents(chosen)
        await until("on") { e.state.codingAgents && e.state.coding.switching == nil && !e.state.busy }
        XCTAssertTrue(enrolls[1].contains("--no-command-shell"), enrolls[1])
        XCTAssertFalse(enrolls[1].contains("--allow-command-shell"), enrolls[1])
    }

    func testAScriptJustWrittenIsLeftForItsTerminal() async throws {
        try codingWorld()
        try write("#!/bin/sh\n", to: home + "/tools/claude", mode: 0o700)
        var env = codingEnvironment()
        var scripts: [URL] = []
        env.openTerminal = { scripts.append($0); return true }
        let e = try await switchedOn(env)
        e.launchTool("claude", folder: home + "/code")
        e.launchTool("claude", folder: home + "/code")
        XCTAssertEqual(scripts.map { exists($0.path) }, [true, true])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                              ofItemAtPath: scripts[0].path)
        e.launchTool("claude", folder: home + "/code")
        XCTAssertEqual(scripts.map { exists($0.path) }, [false, true, true])
    }

    private func tool(_ e: ComputerEngine, _ id: String) -> ComputerCoding.Tool? {
        e.state.coding.tools.first { $0.id == id }
    }

    func testAToolOpensInATerminalThroughThisPairing() async throws {
        try codingWorld()
        try write("#!/bin/sh\n", to: home + "/tools/claude", mode: 0o700)
        var env = codingEnvironment()
        var scripts: [URL] = []
        env.openTerminal = { scripts.append($0); return true }
        let e = try await switchedOn(env)
        XCTAssertEqual(tool(e, "claude")?.installed, true)
        XCTAssertEqual(tool(e, "goose")?.installed, false)
        let folder = home + "/code/it's here"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        e.launchTool("claude", folder: folder)
        XCTAssertNil(e.state.problem)
        let script = try XCTUnwrap(scripts.first)
        let text = read(script.path)
        XCTAssertFalse(text.contains("refresh_token") || text.contains(Self.machine), text)
        // As Terminal runs it.
        let run = Process()
        run.executableURL = script
        run.environment = ["PATH": "/usr/bin:/bin", "HOME": home]
        try run.run()
        run.waitUntilExit()
        XCTAssertEqual(run.terminationStatus, 0)
        XCTAssertEqual(read(dir + "/launched").trimmingCharacters(in: .newlines),
                       "\(folder)|launch claude --creds \(credentialsFile)")
        XCTAssertFalse(exists(script.path), "it takes itself away")
        e.launchTool("claude", folder: home + "/nowhere")
        XCTAssertEqual(e.state.problem, .tool("The folder is not there."))
    }

    func testCommandsAnEarlierBuildReplacedAreGoneAtTheStart() throws {
        let shims = support + "/shims/galopin-shims"
        try FileManager.default.createDirectory(atPath: shims, withIntermediateDirectories: true)
        for file in [support + "/shims/claude-galopin", shims + "/claude", shims + "/opencode"] {
            let id = file.contains("claude") ? "claude" : "opencode"
            try write("#!/bin/sh\n# galopin-setup: \(id) (written by 'galopin setup \(id)')\nexec galopin launch \(id)\n", to: file, mode: 0o700)
        }
        try write("#!/bin/sh\n", to: shims + "/vibe", mode: 0o700)
        let e = engine(codingEnvironment())
        defer { e.shutdown() }
        XCTAssertFalse(exists(support + "/shims/claude-galopin"))
        XCTAssertFalse(exists(shims + "/claude"))
        XCTAssertFalse(exists(shims + "/opencode"))
        XCTAssertTrue(exists(shims + "/vibe"), "not written by galopin")
        try FileManager.default.removeItem(atPath: shims + "/vibe")
        ComputerEngine.removeOldCommands(support: support)
        XCTAssertFalse(exists(shims))
    }

    private func leftoversEnvironment() throws -> ComputerEnvironment {
        var env = codingEnvironment()
        env.isMac = true
        env.processEnvironment["HOME"] = home
        env.applicationDirectories = [home + "/Applications"]
        try write("#!/bin/sh\necho \"$*\" >> \(dir)/launchctl\necho 'Boot-out failed: 113: Could not find service' >&2\nexit 113\n",
                  to: dir + "/fake-launchctl", mode: 0o700)
        env.launchctl = dir + "/fake-launchctl"
        let trashed = dir + "/trash"
        env.trash = { (try? FileManager.default.moveItem(atPath: $0.path, toPath: trashed)) != nil }
        return env
    }

    private var servicePlist: String { home + "/Library/LaunchAgents/org.cerea.galopin.plist" }
    private var connectorAgent: String { home + "/Library/LaunchAgents/org.cerea.connector.plist" }

    func testAnOldServiceIsAskedAboutOnceAndKept() async throws {
        try codingWorld()
        try write("", to: servicePlist)
        let env = try leftoversEnvironment()
        let e = try await switchedOn(env)
        XCTAssertEqual(e.state.leftovers, .init(service: true, connector: false))
        e.answerLeftovers(remove: false)
        XCTAssertNil(e.state.leftovers)
        e.refresh()
        await until("read again") { !e.state.busy }
        XCTAssertNil(e.state.leftovers)
        XCTAssertTrue(exists(servicePlist))
        XCTAssertFalse(exists(dir + "/uninstalled"))
        XCTAssertTrue(ComputerChoices.read(env.supportDirectory).serviceAnswered)
    }

    func testTheConnectorAndTheServiceAreRemovedWhenTheUserSaysSo() async throws {
        try codingWorld()
        try write("", to: servicePlist)
        try write("", to: connectorAgent)
        try FileManager.default.createDirectory(atPath: home + "/Applications/Cerea connector.app",
                                                withIntermediateDirectories: true)
        let e = try await switchedOn(try leftoversEnvironment())
        XCTAssertEqual(e.state.leftovers, .init(service: true, connector: true))
        e.answerLeftovers(remove: true)
        await until("removed") { e.state.leftovers == nil && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertFalse(exists(servicePlist))
        XCTAssertFalse(exists(connectorAgent))
        XCTAssertFalse(exists(home + "/Applications/Cerea connector.app"))
        XCTAssertTrue(exists(dir + "/trash"))
        XCTAssertTrue(read(dir + "/launchctl").contains("bootout gui/"))
    }

    func testAServiceThatStaysIsSaidAndOfferedAgain() async throws {
        try codingWorld()
        try write("", to: servicePlist)
        try write("", to: dir + "/servicefails")
        let env = try leftoversEnvironment()
        let e = try await switchedOn(env)
        e.answerLeftovers(remove: true)
        await until("failed") { e.state.problem != nil && !e.state.busy }
        guard case .leftovers = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertEqual(e.state.leftovers, .init(service: true, connector: false))
        XCTAssertFalse(ComputerChoices.read(env.supportDirectory).serviceAnswered)
    }

}
#endif
