#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Taking over a pairing whose engine is missing, and the user's own providers for coding agents,
/// with the stand-ins of `ComputerEngineTests`.
extension ComputerEngineTests {
    private func agentCredentials(_ engine: String) -> String {
        #"{"cerea_origin":"\#(origin)","issuer":"https://id.example/realm","engine":"\#(engine)","bill_to_default":true,"refresh_token":"a"}"#
    }

    private var plan: String {
        #"{"terminal":"allowed","files":"read","workspaceRoots":["/a"],"permission":{"deny":["web"]},"maxTerminals":3,"allowEngineProviders":true,"allowFreeModels":true}"#
    }

    private func policy(_ directory: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(read(directory + "/policy.json").utf8))) as? [String: Any]) ?? [:]
    }

    private var records: [String: ComputerChoices.Record] { ComputerChoices.read(support).accounts }
    private var installed: [Int32] { read(dir + "/installs").split(separator: "\n").compactMap { Int32($0) } }

    private func ownVibe(sign: Bool = false) throws {
        try write("x", to: support + "/bin/galopin-vibe/venv/bin/python", mode: 0o700)
        if sign { try write("x", to: support + "/bin/galopin-vibe/venv/bin/vibe", mode: 0o700) }
    }

    /// Another app's pairing with coding agents, its galopin running.
    private func otherAgents(_ engine: String) async throws -> Process {
        try write(agentCredentials(engine), to: defaultDirectory + "/credentials.json")
        try write(Self.machine, to: defaultDirectory + "/machine-id")
        return try await other(defaultDirectory)
    }

    private func offeredWith(_ engine: String?) -> ComputerState.Phase {
        .notConnected(existing: .init(codingAgents: true, inUse: true, engine: engine))
    }

    func testTakingOverInstallsTheMissingEngineBeforeStoppingTheOther() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/slowengine")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(records, [:])
        XCTAssertEqual(e.state.phase, offeredWith("goose"))
        // Pressed again, and the other button: nothing more happens.
        e.takeOver(stopOther: true)
        e.connect()
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertFalse(running.isRunning)
        XCTAssertNil(e.state.takeOverInstall)
        XCTAssertNil(e.state.problem)
        // The one before the other was stopped, and the check every start of the connection makes.
        XCTAssertEqual(installed.count, 2)
        XCTAssertEqual(enrolls, [])
        XCTAssertEqual(records["s\nu1"]?.takenOver, true)
    }

    /// Nothing changed: the other galopin runs, no record, the offer is shown.
    private func assertLeftAlone(_ e: ComputerEngine, _ running: Process, _ engine: String, line: UInt = #line) {
        XCTAssertTrue(running.isRunning, line: line)
        XCTAssertEqual(records, [:], line: line)
        XCTAssertEqual(e.state.phase, offeredWith(engine), line: line)
        XCTAssertNil(e.state.takeOverInstall, line: line)
    }

    func testAFailedInstallLeavesTheOtherAppsConnection() async throws {
        let running = try await otherAgents("vibe")
        try write("", to: dir + "/nouv")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("vibe") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("failed") { e.state.problem != nil && !e.state.busy }
        guard case .engine(let why) = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertTrue(why.contains("uv"), why)
        assertLeftAlone(e, running, "vibe")
    }

    func testCancellingTheInstallLeavesTheOtherAppsConnection() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/slowengine")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        e.cancelConnect()
        await until("cancelled") { !e.state.busy && installed.allSatisfy(ended) }
        XCTAssertNil(e.state.problem)
        assertLeftAlone(e, running, "goose")
        // It can be asked again.
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        e.takeOver(stopOther: true)
        await until("online") { e.state.phase == online && !e.state.busy }
    }

    func testSigningOutDuringTheInstallLeavesTheOtherAppsConnection() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/slowengine")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        e.setAccount(nil)
        await until("ended") { installed.allSatisfy(ended) }
        await e.stopped()
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(records, [:])
        XCTAssertNil(e.state.takeOverInstall)
        e.setAccount(ComputerAccount(client: client, key: "s\nu1"))
        await until("offered again") { e.state.phase == offeredWith("goose") && !e.state.busy }
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        e.takeOver(stopOther: true)
        await until("online") { e.state.phase == online && !e.state.busy }
    }

    func testATakenOverVibeKeepsItsOwnPlan() async throws {
        _ = try await otherAgents("vibe")
        try write(plan, to: defaultDirectory + "/policy.json")
        try ownVibe()
        let before = read(defaultDirectory + "/policy.json")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith(nil) && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(read(defaultDirectory + "/policy.json"), before)
        XCTAssertEqual(e.state.coding.ownPlan, true)
        // Changed here, though the pairing is another app's.
        e.setOwnPlan(false)
        await until("changed") { e.state.coding.ownPlan == false && e.state.phase == online && !e.state.busy }
        XCTAssertEqual(policy(defaultDirectory)["allowFreeModels"] as? Bool, false)
        XCTAssertEqual(policy(defaultDirectory)["maxTerminals"] as? Int, 3)
        XCTAssertEqual(enrolls, [])
    }

    func testQuittingDuringTheInstallLeavesTheOtherAppsConnection() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/slowengine")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        await e.shutdownInBackground()
        await until("ended") { installed.allSatisfy(ended) }
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(records, [:])
    }

    func testAnInstallThatLeavesNoCopyIsSaidAndNothingIsTakenOver() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/noinstall")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(e.state.problem, .engine("goose could not be installed."))
        assertLeftAlone(e, running, "goose")
    }

    /// Stopped from the list of engines: nothing to say.
    func testStoppingTheInstallBeforeATakeOverSaysNothing() async throws {
        let running = try await otherAgents("goose")
        try write("", to: dir + "/slowengine")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        e.stopEngineInstall()
        await until("stopped") { !e.state.busy && installed.allSatisfy(ended) }
        XCTAssertNil(e.state.problem)
        assertLeftAlone(e, running, "goose")
    }

    func testAPairingAlreadyTakenOverAndHeldInstallsBeforeStoppingTheOther() async throws {
        let running = try await otherAgents("goose")
        try write("x", to: support + "/bin/galopin-goose/goose")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith(nil) && !e.state.busy }
        e.takeOver(stopOther: false)
        await until("held") { e.state.phase == held(running) && !e.state.busy }
        try FileManager.default.removeItem(atPath: support + "/bin/galopin-goose")
        try write("", to: dir + "/slowengine")
        e.takeOver(stopOther: true)
        await until("installing") { e.state.takeOverInstall?.line.hasPrefix("Installing goose") == true }
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(e.state.phase, held(running))
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertFalse(running.isRunning)
        XCTAssertNil(e.state.problem)
    }

    private func held(_ process: Process) -> ComputerState.Phase {
        .connected(.heldByAnother(pid: process.processIdentifier))
    }

    func testThePlanIsNotChangedWhileAnotherHoldsThePairing() async throws {
        let running = try await otherAgents("vibe")
        try write(plan, to: defaultDirectory + "/policy.json")
        try ownVibe()
        let before = read(defaultDirectory + "/policy.json")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith(nil) && !e.state.busy }
        e.takeOver(stopOther: false)
        await until("held") { e.state.phase == held(running) && !e.state.busy }
        let refused = ComputerState.Problem.agents("Another app runs this connection. Stop it first, then change this.")
        e.setOwnPlan(false)
        XCTAssertEqual(e.state.problem, refused)
        XCTAssertEqual(e.state.coding.ownPlan, true)
        XCTAssertEqual(read(defaultDirectory + "/policy.json"), before)
        // Switched off here, the screen no longer says it is held: the lock still tells.
        e.stop()
        e.dismissProblem()
        e.setOwnPlan(false)
        await until("refused") { e.state.problem == refused && !e.state.busy }
        XCTAssertEqual(e.state.coding.ownPlan, true)
        XCTAssertEqual(read(defaultDirectory + "/policy.json"), before)
        XCTAssertTrue(running.isRunning)
    }

    func testAPlanTheRestartCouldNotWriteIsSaidUntilARestartDoes() async throws {
        let e = try await vibeAgents()
        XCTAssertFalse(e.state.coding.planIncomplete)
        try write("", to: dir + "/norefresh")
        e.setOwnPlan(true)
        await until("said") { e.state.coding.planIncomplete && e.state.phase == online && !e.state.busy }
        XCTAssertEqual(records["s\nu1"]?.planPending, true)
        try FileManager.default.removeItem(atPath: dir + "/norefresh")
        e.restartConnection()
        await until("written") { !e.state.coding.planIncomplete && records["s\nu1"]?.planPending == false
            && e.state.phase == online && !e.state.busy }
        // A later start without the models has nothing left to write.
        try write("", to: dir + "/norefresh")
        let ran = runs.count
        e.restartConnection()
        await until("restarted") { runs.count > ran && e.state.phase == online && !e.state.busy }
        XCTAssertFalse(e.state.coding.planIncomplete)
    }

    func testAPairingThatUsesAMissingOpencodeSaysSoBeforeTheTakeOver() async throws {
        _ = try await otherAgents("opencode")
        var env = environment()
        env.toolDirectories = []
        // /usr/bin too: the fake galopin calls `dirname`, which macOS has only there, and no opencode.
        env.processEnvironment["PATH"] = dir + "/tools:/bin:/usr/bin"
        let e = engine(env)
        let missing = ComputerState.Phase.notConnected(existing: .init(codingAgents: true, inUse: true, opencodeMissing: true))
        await until("warned") { e.state.phase == missing && !e.state.busy }
        try write("#!/bin/sh\n", to: dir + "/tools/opencode", mode: 0o700)
        e.refresh()
        await until("found") { e.state.phase == offeredWith(nil) && !e.state.busy }
        try FileManager.default.removeItem(atPath: dir + "/tools/opencode")
        e.refresh()
        await until("warned again") { e.state.phase == missing && !e.state.busy }
        e.takeOver(stopOther: true)
        await until("online") { e.state.phase == online && !e.state.busy }
    }

    func testConnectingOnItsOwnLeavesTheOtherAppsPairing() async throws {
        let running = try await otherAgents("goose")
        let before = read(defaultDirectory + "/credentials.json")
        let e = engine()
        await until("offered") { e.state.phase == offeredWith("goose") && !e.state.busy }
        e.connect()
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(enrolls.count, 1)
        XCTAssertTrue(enrolls[0].contains("--connectors-only"), enrolls[0])
        XCTAssertTrue(enrolls[0].contains("--creds \(own)/credentials.json"), enrolls[0])
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(read(defaultDirectory + "/credentials.json"), before)
        XCTAssertEqual(records["s\nu1"]?.directory, own)
        XCTAssertEqual(records["s\nu1"]?.takenOver, false)
        XCTAssertFalse(e.state.codingAgents)
        e.refresh()
        await until("read again") { !e.state.busy }
        try await look(e)
        XCTAssertEqual(e.state.phase, online, "the other pairing is not offered over the new one")
    }

    func testTheOwnProvidersBecomeFlags() {
        func flags(_ change: (inout GalopinArguments.PairOptions) -> Void) -> [String] {
            var o = GalopinArguments.PairOptions(agent: true, engine: "opencode")
            change(&o)
            return GalopinArguments.enroll(address: "https://c.example", options: o, home: "/h")
        }
        XCTAssertFalse(flags { _ in }.contains { $0 == "--allow-opencode-provider" || $0 == "--allow-free-models" })
        let both = flags { $0.allowEngineProviders = true; $0.allowFreeModels = true }
        XCTAssertTrue(both.contains("--allow-opencode-provider") && both.contains("--allow-free-models"), "\(both)")
        let project = flags { $0.allowEngineProviders = true; $0.allowProjectConfig = true }
        XCTAssertTrue(project.contains("--allow-project-config"))
        XCTAssertFalse(project.contains("--allow-opencode-provider"), "galopin refuses the two together")
    }

    func testOnlyTheChoicesAnEngineShowsAreTaken() {
        var o = ComputerCoding.Options()
        o.ownProviders = true
        o.freeModels = true
        o.projectConfig = true
        XCTAssertFalse(o.fitted.ownProviders)
        XCTAssertTrue(o.fitted.freeModels)
        o.choose(engine: "vibe")
        XCTAssertEqual([o.ownProviders, o.freeModels, o.projectConfig], [false, false, false])
        o.ownProviders = true
        XCTAssertTrue(o.fitted.ownProviders, "enough by itself")
        XCTAssertFalse(o.fitted.freeModels)
        o.noVibeSearch = true
        XCTAssertTrue(o.fitted.noVibeSearch)
        o.choose(engine: "goose")
        XCTAssertEqual([o.ownProviders, o.freeModels, o.noVibeSearch], [false, false, false])
    }

    func testTheOwnProvidersAreReadBackFromTheFiles() throws {
        let config = own + "/opencode.json"
        try write(#"{"engine":"vibe"}"#, to: own + "/credentials.json")
        try write(#"{"files":"read"}"#, to: own + "/policy.json")
        var chosen = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertEqual([chosen.ownProviders, chosen.freeModels], [false, false])
        chosen.ownProviders = true
        chosen.noVibeSearch = true
        try AgentPolicy.align(directory: own, with: chosen)
        var back = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertEqual([back.ownProviders, back.freeModels, back.noVibeSearch], [true, false, true])
        XCTAssertEqual(policy(own)["noVibeSearch"] as? Bool, true)
        chosen.noVibeSearch = false
        try AgentPolicy.align(directory: own, with: chosen)
        XCTAssertNil(policy(own)["noVibeSearch"], "left out when false")
        // What an earlier version wrote for the plan is the plan, not a choice of free models.
        try write(plan, to: own + "/policy.json")
        back = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertEqual([back.ownProviders, back.freeModels], [true, false])
        XCTAssertTrue(AgentPolicy.options(directory: own, fallbackEngine: "goose", ownFreeModels: true).freeModels)
        let mode = try FileManager.default.attributesOfItem(atPath: own + "/policy.json")[.posixPermissions]
        XCTAssertEqual((mode as? NSNumber)?.intValue, 0o600)
        // Connectors only: a Vibe's plan is not offered for another engine.
        try write(#"{"mode":"connectors"}"#, to: own + "/credentials.json")
        XCTAssertFalse(AgentPolicy.options(directory: own, fallbackEngine: "goose").freeModels)
        chosen.ownProviders = false
        chosen.freeModels = false
        try AgentPolicy.align(directory: own, with: chosen)
        XCTAssertEqual(policy(own)["allowFreeModels"] as? Bool, false)

        // opencode's own config says whether its providers were kept, where the policy doesn't.
        try write(#"{"files":"read"}"#, to: own + "/policy.json")
        try write(#"{"engine":"opencode","opencode_config":"\#(config)"}"#, to: own + "/credentials.json")
        try write(#"{"provider":{"pystino":{}},"enabled_providers":["pystino"]}"#, to: config)
        XCTAssertFalse(AgentPolicy.options(directory: own, fallbackEngine: "goose").ownProviders)
        try write(#"{"provider":{"pystino":{}}}"#, to: config)
        back = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertTrue(back.ownProviders)
        try write("not json", to: config)
        XCTAssertFalse(AgentPolicy.options(directory: own, fallbackEngine: "goose").ownProviders)
        // The policy's own word goes before the config, and opencode's two choices stay two.
        try write(#"{"allowEngineProviders":true,"allowFreeModels":true}"#, to: own + "/policy.json")
        back = AgentPolicy.options(directory: own, fallbackEngine: "goose")
        XCTAssertEqual([back.ownProviders, back.freeModels], [true, true])
    }

    /// Coding agents are off and a Vibe's plan is still in the policy: opencode, offered next, goes
    /// by its own config.
    func testAVibesPlanDoesNotTickOpencodesProviders() throws {
        try write(#"{"mode":"connectors"}"#, to: own + "/credentials.json")
        try write(plan, to: own + "/policy.json")
        XCTAssertFalse(AgentPolicy.options(directory: own, fallbackEngine: "opencode").ownProviders)
        try FileManager.default.removeItem(atPath: own + "/credentials.json")
        XCTAssertFalse(AgentPolicy.options(directory: own, fallbackEngine: "opencode").ownProviders)
    }

    func testAnotherEngineLeavesVibesSearchChoice() throws {
        try write(#"{"noVibeSearch":true}"#, to: own + "/policy.json")
        for engine in ["opencode", "goose"] {
            var chosen = ComputerCoding.Options()
            chosen.engine = engine
            try AgentPolicy.align(directory: own, with: chosen)
            XCTAssertEqual(policy(own)["noVibeSearch"] as? Bool, true, engine)
        }
    }

    private final class Keychain: @unchecked Sendable {
        private let lock = NSLock()
        private var answer = MistralSignIn.notFound
        var value: MistralSignIn {
            get { lock.lock(); defer { lock.unlock() }; return answer }
            set { lock.lock(); answer = newValue; lock.unlock() }
        }
    }

    /// Coding agents switched on with Vibe, through the form.
    private func vibeAgents(_ env: ComputerEnvironment? = nil, plan own: Bool = false,
                            noSearch: Bool = false) async throws -> ComputerEngine {
        fake.set { $0.meExtra = #"{"user":{"id":"u1","name":"Ada"},"features":{"localConnectors":true,"agents":true}}"# }
        try FileManager.default.createDirectory(atPath: home + "/code", withIntermediateDirectories: true)
        try write(agentCredentials("vibe"), to: dir + "/agentcreds.json")
        let e = await connected(env)
        server.set { $0.agents["c1"] = (false, true, false) }
        var o = ComputerCoding.Options()
        o.choose(engine: "vibe")
        o.folders = [home + "/code"]
        o.ownProviders = own
        o.noVibeSearch = noSearch
        e.enableAgents(o)
        await until("on") { e.state.coding.confirmation == .confirmed && e.state.coding.switching == nil && !e.state.busy
            && e.state.phase == online }
        await until("proven") { records["s\nu1"]?.proving == nil }
        return e
    }

    func testSwitchingVibeOnWithTheOwnPlanPassesOneFlag() async throws {
        let e = try await vibeAgents(plan: true)
        XCTAssertTrue(enrolls[1].contains("--allow-opencode-provider"), enrolls[1])
        XCTAssertFalse(enrolls[1].contains("--allow-free-models"), enrolls[1])
        XCTAssertFalse(enrolls[1].contains("--no-vibe-search"), enrolls[1])
        XCTAssertEqual(e.state.coding.options.engine, "vibe")
        XCTAssertEqual(e.state.coding.ownPlan, true)
    }

    func testVibeSwitchedOnWithoutItsSearchPassesTheFlag() async throws {
        let e = try await vibeAgents(plan: true, noSearch: true)
        XCTAssertTrue(enrolls[1].contains("--no-vibe-search"), enrolls[1])
        XCTAssertTrue(e.state.coding.options.noVibeSearch)
    }

    func testTheSearchIsSwitchedWithTheConnectionRestarted() async throws {
        let e = try await vibeAgents(plan: true)
        await until("one galopin") { alive.count == 1 }
        var before = alive
        e.setVibeSearch(false)
        XCTAssertTrue(e.state.coding.options.noVibeSearch)
        await until("restarted") { e.state.phase == online && !e.state.busy && alive.count == 1 && alive != before }
        XCTAssertEqual(policy(own)["noVibeSearch"] as? Bool, true)
        // galopin turns it off at any start: nothing is left to rewrite.
        XCTAssertEqual(records["s\nu1"]?.planPending, false)
        try write("", to: dir + "/norefresh")
        before = alive
        e.setVibeSearch(true)
        await until("said") { e.state.coding.planIncomplete && e.state.phase == online && !e.state.busy }
        XCTAssertNil(policy(own)["noVibeSearch"])
        XCTAssertEqual(enrolls.count, 2)
    }

    /// Both fields, as an earlier version wrote them, and a free choice of the user's own.
    func testTheFreeModelsTheUserAllowedStayAndThoseOfThePlanGo() async throws {
        let e = try await vibeAgents()
        try write(plan, to: own + "/policy.json")
        e.refresh()
        await until("read") { e.state.coding.ownPlan == true && !e.state.busy }
        e.setOwnPlan(false)
        await until("off") { e.state.coding.ownPlan == false && e.state.phase == online && !e.state.busy }
        XCTAssertEqual(policy(own)["allowFreeModels"] as? Bool, false)

        try write(#"{"allowFreeModels":true}"#, to: own + "/policy.json")
        e.setOwnPlan(true)
        await until("on") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(policy(own)["allowEngineProviders"] as? Bool, true)
        e.setOwnPlan(false)
        await until("off again") { e.state.coding.ownPlan == false && e.state.phase == online && !e.state.busy }
        XCTAssertEqual(policy(own)["allowFreeModels"] as? Bool, true)
    }

    func testChangingThePlanRestartsTheConnectionWithoutConnectingAgain() async throws {
        let e = try await vibeAgents()
        try write(#"{"terminal":"allowed","workspaceRoots":["/a"],"permission":{"deny":["web"]},"maxTerminals":3}"#,
                  to: own + "/policy.json")
        let (machine, credentials) = (read(own + "/machine-id"), read(own + "/credentials.json"))
        XCTAssertEqual(e.state.coding.ownPlan, false)
        await until("one galopin") { alive.count == 1 }
        let first = alive
        e.setOwnPlan(true)
        XCTAssertEqual(e.state.coding.ownPlan, true)
        await until("restarted") { e.state.phase == online && !e.state.busy && alive.count == 1 && alive != first }
        XCTAssertEqual(e.state.coding.ownPlan, true)
        XCTAssertEqual(policy(own)["allowEngineProviders"] as? Bool, true)
        XCTAssertNil(policy(own)["allowFreeModels"])
        XCTAssertEqual(policy(own)["maxTerminals"] as? Int, 3)
        XCTAssertEqual(policy(own)["workspaceRoots"] as? [String], ["/a"])
        XCTAssertEqual((policy(own)["permission"] as? [String: Any])?["deny"] as? [String], ["web"])
        XCTAssertEqual(read(own + "/machine-id"), machine)
        XCTAssertEqual(read(own + "/credentials.json"), credentials)
        XCTAssertEqual(enrolls.count, 2)

        e.stop()
        await until("stopped") { alive.isEmpty }
        let ran = runs.count
        e.setOwnPlan(false)
        await until("written") { e.state.coding.ownPlan == false && !e.state.busy }
        XCTAssertEqual(policy(own)["allowEngineProviders"] as? Bool, false)
        XCTAssertNil(policy(own)["allowFreeModels"])
        XCTAssertEqual(e.state.phase, .connected(.off))
        XCTAssertEqual(runs.count, ran)

        // A damaged or missing policy is not replaced.
        for damaged in ["nonsense", nil] {
            if let damaged { try write(damaged, to: own + "/policy.json") }
            else { try FileManager.default.removeItem(atPath: own + "/policy.json") }
            e.dismissProblem()
            e.setOwnPlan(true)
            XCTAssertEqual(e.state.problem,
                           .agents("The connection's settings on this Mac can't be read, so nothing was changed."))
            XCTAssertEqual(e.state.coding.ownPlan, false)
            XCTAssertEqual(read(own + "/policy.json"), damaged ?? "")
        }
    }

    func testAnotherEngineHasNoPlanToSwitch() async throws {
        fake.set { $0.meExtra = #"{"user":{"id":"u1","name":"Ada"},"features":{"localConnectors":true,"agents":true}}"# }
        let e = await connected()
        XCTAssertNil(e.state.coding.ownPlan)
        e.setOwnPlan(true)
        XCTAssertNil(e.state.coding.ownPlan)
        XCTAssertFalse(exists(own + "/policy.json"))
    }

    func testASignInMadeLaterAsksForARestart() async throws {
        let keychain = Keychain()
        var env = environment()
        env.mistralSignIn = { keychain.value }
        var scripts: [URL] = []
        env.openTerminal = { scripts.append($0); return true }
        try ownVibe(sign: true)
        let e = try await vibeAgents(env, plan: true)
        await until("looked") { e.state.coding.mistral == .notFound }
        XCTAssertTrue(e.state.coding.canSignIn)
        XCTAssertFalse(e.state.coding.restartForSignIn)
        e.signInToMistral()
        XCTAssertNil(e.state.problem)
        let script = read(try XCTUnwrap(scripts.first).path)
        XCTAssertTrue(script.contains("exec '\(support)/bin/galopin-vibe/venv/bin/vibe' --setup\n"), script)
        keychain.value = .found
        e.refresh()
        await until("asks") { e.state.coding.restartForSignIn && !e.state.busy }
        let first = alive
        e.restartConnection()
        await until("restarted") { e.state.phase == online && !e.state.busy && alive.count == 1 && alive != first }
        XCTAssertEqual(e.state.coding.mistral, .found)
        XCTAssertFalse(e.state.coding.restartForSignIn)

        e.stop()
        await until("stopped") { alive.isEmpty }
        e.restartConnection()
        await until("done") { !e.state.busy }
        XCTAssertEqual(e.state.phase, .connected(.off))
        XCTAssertEqual(alive, [])
    }
}
#endif
