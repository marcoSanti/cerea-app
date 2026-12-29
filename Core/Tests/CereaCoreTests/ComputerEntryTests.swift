#if os(macOS) || os(Linux)
import XCTest
#if canImport(Glibc)
import Glibc
#endif
@testable import CereaCore

/// One Mac, one entry: `galopin enroll` in Terminal on the app's own pairing, and this Mac listed
/// twice, with the stand-ins of `ComputerEngineTests`.
extension ComputerEngineTests {
    private var file: String { own + "/credentials.json" }
    private var otherMachine: String { "11111111111111111111111111111111" }
    private var records: [String: ComputerChoices.Record] { ComputerChoices.read(support).accounts }
    private var installs: [Int32] { read(dir + "/installs").split(separator: "\n").compactMap { Int32($0) } }
    private func held(_ e: ComputerEngine) -> Bool {
        if case .connected(.heldByAnother) = e.state.phase { return true }
        return false
    }

    private func agentsWorld() {
        fake.set { $0.meExtra = #"{"user":{"id":"u1","name":"Ada","email":"ada@x.org"},"features":{"localConnectors":true,"agents":true}}"# }
    }

    private func enrolled(_ engine: String, token: String = "a") -> String {
        #"{"cerea_origin":"\#(origin)","issuer":"https://id.example/realm","engine":"\#(engine)","bill_to_default":true,"refresh_token":"\#(token)"}"#
    }

    /// What `galopin enroll` does to the app's pairing: waits for the lock while the app's galopin is
    /// asked to stop, and holds it until `release`.
    private func terminal(_ directory: String) async throws -> Process {
        let flag = dir + "/terminal-holds"
        try write("", to: flag)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", #"open(F, ">>", $ARGV[0]) or die; flock(F, 2) or die; truncate(F, 0); select(F); $| = 1; print "$$\n"; select(undef, undef, undef, 0.02) while -e $ARGV[1]"#,
                       directory + "/credentials.json.running", flag]
        try p.run()
        others.append(p)
        // The app's galopin, if it runs on this pairing. It may not have the lock yet: the engine says
        // "online" once galopin is started and the server lists the computer, so it is asked for again.
        var ended: Set<Int32> = []
        await until("the terminal holds the pairing") {
            let holder = InstanceLock.holder(credentialsFile: directory + "/credentials.json")?.pid
            if let holder, holder != p.processIdentifier, runs.contains(holder) || directory == own,
               ended.insert(holder).inserted { kill(holder, SIGTERM) }
            return holder == p.processIdentifier
        }
        return p
    }

    private func release(_ p: Process) async throws {
        try FileManager.default.removeItem(atPath: dir + "/terminal-holds")
        await until("released") { !p.isRunning }
    }

    private func pending() { server.set { $0.agents["c1"] = (true, true, false) } }

    private func settle() async throws { try await Task.sleep(nanoseconds: 300_000_000) }

    // MARK: galopin enroll in Terminal

    func testATerminalEnrolmentIsReadCheckedAndRunOnceTheLockIsFree() async throws {
        agentsWorld()
        let e = await connected()
        e.addFolder(home, write: false)
        await until("shared") { e.state.folders.count == 1 && !e.state.busy }
        let holder = try await terminal(own)
        await until("held") { held(e) }
        let started = runs.count
        try await settle()
        XCTAssertEqual(runs.count, started, "never started while held")
        pending()
        try write(enrolled("goose"), to: file)
        try await release(holder)
        await until("waiting for the confirmation") {
            e.state.phase == online && e.state.codingAgents && e.state.coding.confirmation == .waiting && !e.state.busy
                && e.state.folders.count == 1
        }
        XCTAssertNil(e.state.problem)
        XCTAssertGreaterThanOrEqual(installs.count, 1)
        await until("one galopin") { alive.count == 1 }
        XCTAssertEqual(enrolls.count, 1, "the app signed in once, when it connected")
        XCTAssertEqual(records["s\nu1"]?.unverified, false)
        XCTAssertEqual(server.removed, [])
    }

    func testALockTakenAgainAndAgainStartsNothingWhileHeld() async throws {
        let e = await connected()
        for _ in 0..<3 {
            let holder = try await terminal(own)
            await until("held") { held(e) }
            let started = runs.count
            try await settle()
            XCTAssertEqual(runs.count, started)
            try await release(holder)
            await until("running again") { e.state.phase == online && alive.count == 1 }
        }
    }

    func testStopWinsOverTheLockComingFree() async throws {
        let e = await connected()
        let holder = try await terminal(own)
        await until("held") { held(e) }
        e.stop()
        let started = runs.count
        try await release(holder)
        try await settle()
        XCTAssertEqual(runs.count, started)
        XCTAssertEqual(e.state.phase, .connected(.off))
        XCTAssertNil(e.lockWatch)
    }

    func testSigningOutOrQuittingWhileHeldStartsNothing() async throws {
        let e = await connected()
        var holder = try await terminal(own)
        await until("held") { held(e) }
        e.setAccount(nil)
        let started = runs.count
        try await release(holder)
        try await settle()
        XCTAssertEqual(runs.count, started)
        e.setAccount(ComputerAccount(client: client, key: "s\nu1"))
        await until("back") { e.state.phase == online && !e.state.busy }
        holder = try await terminal(own)
        await until("held") { held(e) }
        await e.shutdownInBackground()
        let after = runs.count
        try await release(holder)
        try await settle()
        XCTAssertEqual(runs.count, after)
    }

    /// The enrolment finished, and an engine to install before the start.
    private func enrolledWhileHeld(_ engine: String) async throws -> ComputerEngine {
        agentsWorld()
        let e = await connected()
        let holder = try await terminal(own)
        await until("held") { held(e) }
        pending()
        try write(enrolled(engine), to: file)
        try await release(holder)
        return e
    }

    func testStopDuringTheInstallStartsNothing() async throws {
        try write("", to: dir + "/slowengine")
        let e = try await enrolledWhileHeld("goose")
        await until("installing") { e.state.coding.engines.first { $0.id == "goose" }?.working?.hasPrefix("Installing") == true }
        let started = runs.count
        XCTAssertEqual(e.state.phase, .connected(.starting))
        XCTAssertTrue(!e.state.busy || e.state.confirming, "Stop can be pressed")
        e.stop()
        await until("ended") { installs.allSatisfy(ended) && e.state.coding.engines.allSatisfy { $0.working == nil } }
        try await settle()
        XCTAssertEqual(runs.count, started)
        XCTAssertEqual(e.state.phase, .connected(.off))
        XCTAssertNil(e.state.problem)
        // Started by the user: installed first, then run.
        try FileManager.default.removeItem(atPath: dir + "/slowengine")
        e.start()
        await until("online") { e.state.phase == online && !e.state.busy }
    }

    func testSigningOutOrQuittingDuringTheInstallStartsNothing() async throws {
        try write("", to: dir + "/slowengine")
        let e = try await enrolledWhileHeld("goose")
        await until("installing") { !installs.isEmpty }
        let started = runs.count
        e.setAccount(nil)
        await until("ended") { installs.allSatisfy(ended) }
        await e.stopped()
        try await settle()
        XCTAssertEqual(runs.count, started)
        e.setAccount(ComputerAccount(client: client, key: "s\nu1"))
        await until("installing again") { installs.count == 2 }
        await e.shutdownInBackground()
        XCTAssertTrue(installs.allSatisfy(ended))
        XCTAssertEqual(runs.count, started)
    }

    func testAFailedInstallSaysSoAndTheInstallButtonTriesAgain() async throws {
        try write("", to: dir + "/nouv")
        let e = try await enrolledWhileHeld("vibe")
        await until("failed") { e.state.problem != nil && !e.state.busy }
        guard case .engine(let why) = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertTrue(why.contains("uv"), why)
        XCTAssertEqual(e.state.phase, .connected(.failed(why)))
        XCTAssertEqual(alive, [])
        try FileManager.default.removeItem(atPath: dir + "/nouv")
        e.installEngine("vibe")
        await until("online") { e.state.phase == online && !e.state.busy && e.state.codingAgents }
    }

    /// Connected with a shared folder, the pairing then held by Terminal while the provider's
    /// address for whoever it is becomes another one.
    private func heldThenAnotherAddress() async throws -> (ComputerEngine, Process) {
        agentsWorld()
        let flag = dir + "/other-email"
        var env = environment()
        env.signedInEmail = { _ in FileManager.default.fileExists(atPath: flag) ? "bo@x.org" : "ada@x.org" }
        let e = await connected(env)
        e.addFolder(home, write: false)
        await until("shared") { e.state.folders.count == 1 && !e.state.busy }
        let holder = try await terminal(own)
        await until("held") { held(e) }
        try write("", to: flag)
        return (e, holder)
    }

    func testAnotherAccountsSignInInTheFolderIsSetAsideAndNeverRun() async throws {
        let (e, holder) = try await heldThenAnotherAddress()
        try write(enrolled("opencode", token: "theirs"), to: file)
        try write(otherMachine, to: own + "/machine-id")
        let started = runs.count
        try await release(holder)
        await until("set aside") { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertFalse(exists(file))
        XCTAssertTrue(exists(own + "/files.json"), "this account's folders stay")
        XCTAssertEqual(runs.count, started)
    }

    func testAnotherAddressForAListedComputerWaitsForItToBeOnline() async throws {
        let (e, holder) = try await heldThenAnotherAddress()
        server.set { $0.offline = ["c1"] }
        try write(enrolled("opencode"), to: file)
        try await release(holder)
        await until("run without folders") { alive.count == 1 && e.state.codingAgents && e.state.foldersHeld }
        try await look(e)
        XCTAssertEqual(records["s\nu1"]?.unverified, true)
        XCTAssertFalse(exists(own + "/files.json"))
        server.set { $0.offline = [] }
        e.computerFeed()
        await until("this account's after all") {
            records["s\nu1"]?.unverified == false && exists(own + "/files.json") && e.state.folders.count == 1
        }
        XCTAssertNil(e.state.problem)
    }

    func testWithNoFolderAnotherAddressStillWaitsForItToBeOnline() async throws {
        agentsWorld()
        var env = environment()
        env.signedInEmail = { [flag = dir + "/other-email"] _ in
            FileManager.default.fileExists(atPath: flag) ? "bo@x.org" : "ada@x.org"
        }
        let e = await connected(env)
        let holder = try await terminal(own)
        await until("held") { held(e) }
        try write("", to: dir + "/other-email")
        server.set { $0.offline = ["c1"] }
        try write(enrolled("opencode"), to: file)
        try await release(holder)
        await until("run") { alive.count == 1 && e.state.codingAgents && e.unlistedSince != nil }
        uptime.advance(61)
        e.computerFeed()
        await until("given up") { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertFalse(exists(file))
    }

    func testAPairingMadeAgainThatTheServerDoesNotListGetsNoFolder() async throws {
        agentsWorld()
        let e = await connected()
        e.addFolder(home, write: false)
        await until("shared") { e.state.folders.count == 1 && !e.state.busy }
        let holder = try await terminal(own)
        await until("held") { held(e) }
        try write(enrolled("opencode"), to: file)
        try write(otherMachine, to: own + "/machine-id")
        try await release(holder)
        await until("running, not listed") { alive.count == 1 && records["s\nu1"]?.unverified == true }
        XCTAssertFalse(exists(own + "/files.json"), "held")
        XCTAssertTrue(e.state.foldersHeld)
        await until("counted") { e.unlistedSince != nil }
        uptime.advance(61)
        e.computerFeed()
        await until("given up") { e.state.problem == .otherAccount }
        XCTAssertFalse(exists(file))
        XCTAssertTrue(exists(own + "/files.json"), "given back")
    }

    func testAServerThatCantBeReachedRunsItAndHoldsTheFolders() async throws {
        agentsWorld()
        let e = await connected()
        e.addFolder(home, write: false)
        await until("shared") { e.state.folders.count == 1 && !e.state.busy }
        let holder = try await terminal(own)
        await until("held") { held(e) }
        server.set { $0.computersStatus = 503 }
        try write(enrolled("opencode"), to: file)
        try await release(holder)
        await until("run") { alive.count == 1 && e.state.codingAgents && e.state.problem == .offline }
        XCTAssertFalse(exists(own + "/files.json"))
        server.set { $0.computersStatus = 200 }
        e.computerFeed()
        await until("given back") { exists(own + "/files.json") && e.state.folders.count == 1 }
    }

    func testAPairingMadeAgainBeforeTheRestartIsReadFirst() async throws {
        agentsWorld()
        var env = environment()
        env.supervision = .init(quickExit: 0, retryBase: 0.5, stopGrace: 2)
        let e = await connected(env)
        pending()
        try write(enrolled("goose"), to: file)
        alive.forEach { kill($0, SIGTERM) }
        await until("read, installed and run") {
            e.state.codingAgents && e.state.phase == online && installs.count >= 1 && alive.count == 1
        }
    }

    func testAnEnrolmentWhileTheAppWasShutIsReadAtTheNextLaunch() async throws {
        agentsWorld()
        let first = await connected()
        first.shutdown()
        pending()
        try write(enrolled("goose"), to: file)
        let e = engine()
        await until("online") {
            e.state.phase == online && e.state.codingAgents && e.state.coding.confirmation == .waiting && !e.state.busy
        }
        XCTAssertGreaterThanOrEqual(installs.count, 1)
    }

    func testRenewedTokensAreNotANewPairing() async throws {
        agentsWorld()
        let asked = dir + "/asked", flag = dir + "/other-email"
        var env = environment()
        env.signedInEmail = { _ in
            let file = FileHandle(forWritingAtPath: asked)
            _ = try? file?.seekToEnd()
            try? file?.write(contentsOf: Data("x".utf8))
            return FileManager.default.fileExists(atPath: flag) ? "bo@x.org" : "ada@x.org"
        }
        try write("", to: asked)
        let e = await connected(env)
        e.stop()
        await until { alive.isEmpty }
        let before = read(asked)
        try write("", to: flag)
        try write(credentials(origin).replacingOccurrences(of: "\"r\"", with: "\"renewed\""), to: file)
        e.start()
        await until("online") { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(read(asked), before, "the provider was not asked")
        XCTAssertEqual(records["s\nu1"]?.unverified, false)
        XCTAssertNil(e.state.problem)
        XCTAssertTrue(exists(file))
    }

    // MARK: Listed twice

    private func secondPairing(agents: Bool = false, engine: String = "opencode") throws {
        try write(agents ? enrolled(engine) : credentials(origin), to: defaultDirectory + "/credentials.json")
        try write(otherMachine, to: defaultDirectory + "/machine-id")
        let machine = otherMachine
        server.set { $0.computers.append(("c2", "Laptop", machine)) }
    }

    /// The app connected on its own, and then another pairing found at the next launch.
    private func listedTwice(running: Bool = true, agents: Bool = false,
                             env: ComputerEnvironment? = nil) async throws -> (ComputerEngine, Process?) {
        let first = await connected(env)
        first.shutdown()
        try secondPairing(agents: agents)
        var process: Process?
        if running { process = try await other(defaultDirectory) }
        let e = engine(env)
        await until("found") { e.state.phase == online && e.state.listedTwice != nil && !e.state.busy }
        return (e, process)
    }

    func testAnotherPairingIsFoundAndNotNowIsRemembered() async throws {
        let (e, _) = try await listedTwice(agents: true)
        XCTAssertEqual(e.state.listedTwice?.other.codingAgents, true)
        XCTAssertEqual(e.state.listedTwice?.other.inUse, true)
        XCTAssertEqual(e.state.listedTwice?.later, false)
        e.keepBothForNow()
        XCTAssertEqual(e.state.listedTwice?.later, true)
        XCTAssertFalse(read(support + "/this-computer.json").contains(otherMachine))
        e.shutdown()
        let again = engine()
        await until("remembered") { again.state.listedTwice?.later == true }
    }

    func testConnectingOnItsOwnBesideAnOfferCountsAsNotNow() async throws {
        try secondPairing()
        let e = engine()
        await until("offered") {
            if case .notConnected(.some) = e.state.phase { return !e.state.busy }
            return false
        }
        e.connect()
        await until("connected") { e.state.phase == online && !e.state.busy }
        await until("twice") { e.state.phase == online && e.state.listedTwice != nil && !e.state.busy }
        XCTAssertEqual(e.state.listedTwice?.later, true)
    }

    func testAPairingTheServerDoesNotListIsNotCalledListedTwice() async throws {
        let first = await connected()
        first.shutdown()
        try secondPairing()
        server.set { $0.computers.removeAll { $0.id == "c2" } }
        let e = engine()
        await until("looked") { e.lookedForTwin && e.state.phase == online && !e.state.busy }
        try await settle()
        XCTAssertNil(e.state.listedTwice)
    }

    func testKeepingThisConnectionStopsAndRemovesTheOther() async throws {
        let (e, running) = try await listedTwice()
        e.keepThisConnection()
        await until("one") { e.state.listedTwice == nil && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertFalse(running!.isRunning)
        XCTAssertEqual(server.removed, ["c2"])
        XCTAssertFalse(exists(defaultDirectory + "/credentials.json"))
        XCTAssertTrue(exists(defaultDirectory + "/machine-id"))
        XCTAssertEqual(e.state.phase, online)
    }

    func testTheOtherIsNotRemovedWhenItCantBeStopped() async throws {
        let (e, _) = try await listedTwice(running: false)
        // Not a galopin: never signalled.
        let holder = try await terminal(defaultDirectory)
        e.keepThisConnection()
        await until("said") { e.state.problem != nil && !e.state.busy }
        guard case .listedTwice(let why) = e.state.problem else { return XCTFail("\(e.state.problem as Any)") }
        XCTAssertTrue(why.contains("could not be stopped"), why)
        XCTAssertTrue(holder.isRunning)
        XCTAssertEqual(server.removed, [])
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
        XCTAssertNotNil(e.state.listedTwice)
    }

    func testARemovalThatFailsHalfwayCanBeTriedAgain() async throws {
        let (e, running) = try await listedTwice()
        server.set { $0.deleteStatus = 500 }
        e.keepThisConnection()
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertFalse(running!.isRunning)
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
        XCTAssertNotNil(e.state.listedTwice)
        server.set { $0.deleteStatus = 204 }
        e.keepThisConnection()
        await until("done") { e.state.listedTwice == nil && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertEqual(server.removed, ["c2"])
        XCTAssertFalse(exists(defaultDirectory + "/credentials.json"))
    }

    func testARemovalWhoseAnswerWasLostIsFinishedAtTheNextTry() async throws {
        let (e, _) = try await listedTwice()
        server.set { $0.deleteLost = true }
        e.keepThisConnection()
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(server.removed, ["c2"])
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
        e.keepThisConnection()
        await until("done") { e.state.listedTwice == nil && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertFalse(exists(defaultDirectory + "/credentials.json"))
    }

    func testAnOtherTheServerForgotByItselfIsLeftAsItIs() async throws {
        let (e, running) = try await listedTwice()
        server.set { $0.computers.removeAll { $0.id == "c2" } }
        e.keepThisConnection()
        await until("said") { e.state.problem == .twinUnlisted && !e.state.busy }
        XCTAssertTrue(running!.isRunning)
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
    }

    func testSigningOutOrQuittingAsTheOtherIsBeingRemovedRemovesNothing() async throws {
        var env = environment()
        env.settle = 1
        env.pacing = Pacing(now: { Date() }, sleep: { try await Task.sleep(nanoseconds: UInt64(min($0, 1) * 1e9)) },
                            random: { 0 }, uptime: env.pacing.uptime)
        let (e, running) = try await listedTwice(env: env)
        e.keepThisConnection()
        await until("stopped") { !running!.isRunning }
        e.setAccount(nil)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(server.removed, [])
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
        let again = try await other(defaultDirectory)
        e.setAccount(ComputerAccount(client: client, key: "s\nu1"))
        await until("found again") { e.state.listedTwice != nil && !e.state.busy }
        e.keepThisConnection()
        await until("stopped") { !again.isRunning }
        await e.shutdownInBackground()
        XCTAssertEqual(server.removed, [])
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
    }

    func testUsingTheOtherRemovesTheAppsEntryOnlyOnceTheOtherIsUp() async throws {
        let (e, running) = try await listedTwice(agents: true)
        server.set { $0.offline = ["c2"] }
        e.useOtherConnection()
        await until("switched") { records["s\nu1"]?.takenOver == true && alive.count == 1 && !e.state.busy }
        XCTAssertFalse(running!.isRunning)
        try await settle()
        XCTAssertEqual(server.removed, [], "not up yet")
        XCTAssertTrue(exists(file))
        server.set { $0.offline = [] }
        e.computerFeed()
        await until("removed") { server.removed == ["c1"] && records["s\nu1"]?.replacing == nil }
        XCTAssertFalse(exists(own))
        XCTAssertEqual(e.state.phase, online)
        XCTAssertNil(e.state.listedTwice)
        XCTAssertNil(e.state.problem)
    }

    func testUsingTheOtherKeepsTheAppsConnectionWhenItCantBeStopped() async throws {
        let (e, _) = try await listedTwice(running: false)
        _ = try await terminal(defaultDirectory)
        e.useOtherConnection()
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(records["s\nu1"]?.directory, own)
        XCTAssertEqual(e.state.phase, online)
        XCTAssertEqual(server.removed, [])
    }

    func testTheReplacedEntryIsRemovedAtALaterTryWhenTheServerRefused() async throws {
        let (e, _) = try await listedTwice()
        server.set { $0.deleteStatus = 500 }
        e.useOtherConnection()
        await until("said") { e.state.problem != nil && !e.state.busy && records["s\nu1"]?.takenOver == true }
        XCTAssertTrue(exists(file))
        XCTAssertEqual(records["s\nu1"]?.replacing, own)
        e.shutdown()
        server.set { $0.deleteStatus = 204 }
        let again = engine()
        await until("removed") { server.removed == ["c1"] && records["s\nu1"]?.replacing == nil }
        XCTAssertFalse(exists(own))
        XCTAssertNil(again.state.listedTwice)
    }

    /// Switched to the other one, which the server does not see yet.
    private func replacing() async throws -> ComputerEngine {
        let (e, _) = try await listedTwice()
        server.set { $0.offline = ["c2"] }
        e.useOtherConnection()
        await until("switched") { records["s\nu1"]?.takenOver == true && !e.state.busy && alive.count == 1 }
        return e
    }

    func testDisconnectingAsTheReplacedEntryIsBeingRemovedStillDisconnects() async throws {
        let e = try await replacing()
        server.set {
            $0.deleteDelay = 0.5
            $0.offline = []
        }
        e.computerFeed()
        await until("removing") { server.deletesAsked == 1 }
        e.disconnect()
        await until("both") {
            Set(server.removed) == ["c1", "c2"] && e.state.phase == .notConnected(existing: nil) && !e.state.busy
        }
        XCTAssertEqual(server.deletesAsked, 2, "the replaced one was asked for once")
        XCTAssertFalse(exists(own))
        XCTAssertNil(e.state.problem)
    }

    func testTheReplacedEntryIsLeftWhileAnotherHoldsItsPairing() async throws {
        let e = try await replacing()
        let holder = try await terminal(own)
        server.set { $0.offline = [] }
        try await look(e)
        await until("up") { e.state.phase == online }
        try await look(e)
        XCTAssertEqual(server.removed, [])
        XCTAssertTrue(exists(file))
        e.disconnect()
        await until("said") { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(server.removed, [])
        try await release(holder)
        e.computerFeed()
        e.start()
        await until("removed") {
            e.computerFeed()
            return server.removed == ["c1"] && records["s\nu1"]?.replacing == nil
        }
        XCTAssertFalse(exists(own))
    }

    func testDisconnectingWhileOneIsBeingReplacedRemovesBoth() async throws {
        let (e, _) = try await listedTwice()
        server.set { $0.offline = ["c2"] }
        e.useOtherConnection()
        await until("switched") { records["s\nu1"]?.takenOver == true && !e.state.busy && alive.count == 1 }
        e.disconnect()
        await until("both") { Set(server.removed) == ["c1", "c2"] && !e.state.busy }
        XCTAssertFalse(exists(own))
    }
}
#endif
