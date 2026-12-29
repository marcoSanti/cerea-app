#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

private func notSent(_ message: LiveMessage) -> Bool {
    message.blocks.contains { if case .notSent = $0 { return true } else { return false } }
}

private func body(_ raw: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
}

@MainActor
class LiveFixCase: EngineTestCase {
    func openA() async {
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
    }

    var texts: [String] { Self.texts(engine.state) }

    func replied() async { await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." } }

    /// Holds the next call of this kind and waits for it to arrive after `start`.
    func held(_ kind: String, _ start: @escaping () -> Void) async -> DispatchSemaphore {
        var gate: DispatchSemaphore!
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            gate = chats.hold(kind) { arrived.resume() }
            start()
        }
        return gate
    }

    /// A round trip to the server: what was going to be sent by now has been.
    func roundTrip() async {
        engine.search("Banan")
        await until { $0.sidebar.results != nil }
        engine.search("")
    }

    /// For what changes no state when it happens.
    func eventually(_ check: @escaping () -> Bool, each: @escaping () -> Void = {}) async {
        while !check() {
            each()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func count(_ line: String) -> Int { chats.logged.filter { $0 == line }.count }
}

// MARK: - Sending

@MainActor
final class SendFixTests: LiveFixCase {
    /// B1: the next message follows what the server has, not the one that was not sent.
    func testAfterAMessageThatWasNotSentTheNextOneFollowsWhatTheServerHas() async throws {
        await signIn()
        await openA()
        chats.refuse = (500, "internal")
        engine.send("lost one")
        await until { $0.transcript.messages.last.map(notSent) == true }
        XCTAssertTrue(engine.send("second"))
        await until { !$0.composer.streaming && Self.texts($0).count == 5 && Self.texts($0)[3] == "Hello world." }
        XCTAssertEqual(body(chats.posts[1])["parentId"] as? String, "a-a0")
        // Still there, after what the server has, with no other branch.
        XCTAssertEqual(texts, ["about apples", "Apples answer", "second", "Hello world.", "lost one"])
        XCTAssertTrue(engine.state.transcript.messages.allSatisfy { $0.branchIndex == nil })
        engine.retry(engine.state.transcript.messages.last!.id)
        await until { !$0.composer.streaming && Self.texts($0).count == 6 && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(texts, ["about apples", "Apples answer", "second", "Hello world.", "lost one", "Hello world."])
        XCTAssertTrue(engine.state.transcript.messages.allSatisfy { !notSent($0) && $0.branchIndex == nil })
    }

    /// Written just after signing in, before the models were read.
    func testAMessageSentBeforeTheModelsAreKnownWaitsForThem() async throws {
        let gate = await held("models") { self.engine.submitServer(self.fake.issuer) }
        defer { gate.signal() }
        await until { $0.phase == .signedIn && $0.sidebar.phase == .loaded }
        XCTAssertTrue(engine.state.composer.models.isEmpty)
        engine.open(nil)
        XCTAssertTrue(engine.send("first"))
        await until { !$0.composer.streaming && Self.texts($0) == ["first", "Hello world."] }
        XCTAssertNil(engine.state.notice)
        XCTAssertEqual(engine.state.composer.modelID, "m1")
    }

    /// The first message with a model of the user's own chosen, written while those are being read.
    private func sendBeforeTheOwnModelsAreRead() async {
        chats.customModels = [["id": "custom:c9", "name": "Mine", "baseModelId": "m1"]]
        let gate = await held("custom") { self.engine.submitServer(self.fake.issuer) }
        defer { gate.signal() }
        await until { $0.phase == .signedIn && !$0.composer.models.isEmpty }
        engine.open(nil)
        engine.selectModel("custom:c9")
        XCTAssertTrue(engine.send("first"))
        await until { !$0.composer.streaming && Self.texts($0) == ["first", "Hello world."] }
    }

    func testAChosenModelOfTheUsersOwnIsReadBeforeTheFirstMessage() async throws {
        await sendBeforeTheOwnModelsAreRead()
        XCTAssertEqual(chats.made, ["custom:c9"])
        XCTAssertEqual(count("GET /custom-models"), 2)
    }

    func testAModelOfTheUsersOwnThatCannotBeReadIsNotReplaced() async throws {
        // Both reads of them fail: the one after signing in, and the one before the message.
        chats.customFailures = 2
        await sendBeforeTheOwnModelsAreRead()
        XCTAssertEqual(chats.made, ["custom:c9"])
    }

    func testALinksModelIsTakenForTheNewChatOnlyWhenItIsOne() async throws {
        await signIn()
        engine.open(nil)
        XCTAssertFalse(engine.selectModel(fromLink: "gone"))
        XCTAssertEqual(engine.state.composer.modelID, "m1")
        XCTAssertTrue(engine.selectModel(fromLink: "m1"))
        XCTAssertNil(preferences.string(ChatEngine.Key.model))
        // An open chat's model is never changed by a link.
        engine.open("a")
        XCTAssertFalse(engine.selectModel(fromLink: "m1"))
        XCTAssertEqual(count("PATCH /conversations/a"), 0)
        XCTAssertEqual(count("POST /conversations"), 0)
    }

    func testALinksModelIsForTheChatItStartsAndNeverSaved() async throws {
        chats.customModels = [["id": "custom:c9", "name": "Mine", "baseModelId": "m1"]]
        await signIn()
        engine.open(nil)
        engine.selectModel("m1")
        await until { $0.composer.models.count > 1 }
        XCTAssertTrue(engine.selectModel(fromLink: "custom:c9"))
        XCTAssertEqual(engine.state.composer.modelID, "custom:c9")
        XCTAssertTrue(engine.send("first"))
        await until { !$0.composer.streaming && Self.texts($0) == ["first", "Hello world."] }
        XCTAssertEqual(chats.made, ["custom:c9"])
        XCTAssertEqual(preferences.string(ChatEngine.Key.model), "m1")
        // The next new chat starts with the user's own choice.
        engine.open(nil)
        XCTAssertEqual(engine.state.composer.modelID, "m1")
    }

    func testALinksModelThatTurnsOutNotToBeOneIsSaid() async throws {
        let gate = await held("models") { self.engine.submitServer(self.fake.issuer) }
        defer { gate.signal() }
        await until { $0.phase == .signedIn }
        engine.open(nil)
        XCTAssertTrue(engine.selectModel(fromLink: "gone"))
        gate.signal()
        await until { $0.notice?.what == .linkedModel }
        XCTAssertEqual(engine.state.composer.modelID, "m1")
        XCTAssertNil(preferences.string(ChatEngine.Key.model))
    }

    /// B1: and the same for the first message of a new chat.
    func testAFailedFirstMessageDoesNotBlockTheNewChat() async throws {
        await signIn()
        engine.open(nil)
        chats.refuse = (500, "internal")
        engine.send("first")
        await until { $0.transcript.messages.last.map(notSent) == true }
        XCTAssertTrue(engine.send("second"))
        await until { !$0.composer.streaming && Self.texts($0).count == 3 && Self.texts($0)[1] == "Hello world." }
        XCTAssertNil(body(chats.posts[1])["parentId"])
        XCTAssertEqual(texts, ["second", "Hello world.", "first"])
    }

    /// B2: a message on its way can't be edited into a second one.
    func testEditingAMessageBeingSentIsRefused() async throws {
        await signIn()
        await openA()
        let gate = await held("post") { self.engine.send("once") }
        let id = engine.state.transcript.messages[2].id
        XCTAssertFalse(engine.edit(id, "twice"))
        gate.signal()
        await replied()
        XCTAssertEqual(chats.posts.count, 1)
    }

    /// B2: after a lost answer the chat is read first, and the server's message is edited.
    func testEditingAfterALostAnswerEditsTheMessageTheServerHas() async throws {
        await signIn()
        await openA()
        chats.lose = 4
        engine.send("first words")
        await until { $0.transcript.messages.last.map(notSent) == true }
        let failed = engine.state.transcript.messages.last!
        XCTAssertTrue(engine.edit(failed.id, "better words"))
        await until { !$0.composer.streaming && Self.texts($0).contains("better words") && Self.texts($0).last == "Hello world." }
        let last = body(chats.posts.last!)
        XCTAssertEqual(last["mode"] as? String, "edit")
        XCTAssertEqual(last["targetId"] as? String, failed.id)
        XCTAssertEqual(chats.posts.filter { body($0)["mode"] as? String == "send" }.count, 4, "the one send and its repeats")
        XCTAssertEqual(texts, ["about apples", "Apples answer", "better words", "Hello world."])
        XCTAssertEqual(engine.state.transcript.messages[2].branchCount, 2)
    }

    /// B2: trying again what did arrive sends nothing.
    func testTryingAgainWhatArrivedSendsNothing() async throws {
        await signIn()
        await openA()
        chats.lose = 4
        engine.send("there already")
        await until { $0.transcript.messages.last.map(notSent) == true }
        engine.retry(engine.state.transcript.messages.last!.id)
        await until { $0.transcript.messages.count == 4 && !$0.transcript.messages.contains(where: notSent) }
        XCTAssertEqual(chats.posts.count, 4)
        XCTAssertEqual(texts.filter { $0 == "there already" }.count, 1)
    }

    /// S2: a Stop belongs to the delivery it was pressed on.
    func testAStopIsNotCarriedToTheNextTry() async throws {
        pacing = TestPacing { $0 >= 5 }
        make()
        await signIn()
        await openA()
        chats.refuse = (500, "internal")
        let gate = await held("post") { self.engine.send("go") }
        engine.stop()
        gate.signal()
        await until { $0.transcript.messages.last.map(notSent) == true }
        engine.retry(engine.state.transcript.messages.last!.id)
        await replied()
        await roundTrip()
        XCTAssertEqual(chats.stops, [])
    }

    /// A Stop ends a send that waits for the network.
    func testStopEndsASendThatWaitsOnTheNetwork() async throws {
        pacing = TestPacing { $0 >= 0.1 }
        make()
        await signIn()
        await openA()
        chats.lose = 10
        engine.send("stuck")
        await eventually { self.chats.posts.count == 1 }
        engine.stop()
        await until { !$0.composer.streaming && $0.transcript.messages.last.map(notSent) == true }
        XCTAssertEqual(chats.posts.count, 1)
    }

    /// S3: a page asked for before a send does not undo it.
    func testAPageReadBeforeASendDoesNotTakeItAway() async throws {
        await signIn()
        await openA()
        let gate = await held("messages") { self.engine.setActive(true) }
        engine.send("q2")
        await replied()
        states = []
        gate.signal()
        await eventually { self.count("GET /conversations/a/messages") >= 3 }
        await roundTrip()
        for state in states + [engine.state] {
            XCTAssertEqual(Self.texts(state), ["about apples", "Apples answer", "q2", "Hello world."])
            XCTAssertFalse(state.composer.streaming, "a finished reply stays finished")
        }
    }

    /// S4: the next follower, and a Stop, go on from what was shown.
    func testTheEventNumberFollowsWhatIsShown() async throws {
        await signIn()
        await openA()
        chats.holdReplies = true
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        let reply = engine.state.transcript.messages.last!.id
        engine.open("b")
        _ = chats.hold("messages") {}
        engine.open("a")
        let events = { self.fake.requests.filter { $0.path.contains("/\(reply)/events") } }
        await eventually { events().count >= 2 }
        XCTAssertTrue(events()[1].path.hasSuffix("after=2"), events()[1].path)
    }

    /// S5: the model just chosen is the one the message goes with.
    func testASendWaitsForTheModelChange() async throws {
        await signIn()
        await openA()
        let gate = await held("patch") { self.engine.selectModel("m1") }
        engine.send("with the new one")
        await roundTrip()
        XCTAssertEqual(chats.posts.count, 0)
        gate.signal()
        await replied()
        XCTAssertEqual(chats.posts.count, 1)
    }

    /// S6: an edit keeps the files.
    func testEditingAMessageKeepsItsFiles() async throws {
        chats.add("f", title: "Files", turns: [])
        chats.put(.init(id: "f-u", parent: nil, role: "user", text: "see this", status: nil,
                        files: [["fileId": "F", "versionId": "V", "name": "n.txt", "mime": "text/plain"]]), in: "f")
        chats.put(.init(id: "f-a", parent: "f-u", role: "assistant", text: "seen", status: "done"), in: "f")
        await signIn()
        engine.open("f")
        await until { $0.transcript.messages.count == 2 }
        engine.edit("f-u", "see that")
        await replied()
        XCTAssertEqual(body(chats.posts[0])["files"] as? [[String: String]], [["fileId": "F", "versionId": "V"]])
    }

    /// Refused while a reply is written: the editor keeps the words.
    func testARefusedEditSaysSo() async throws {
        await signIn()
        await openA()
        chats.holdReplies = true
        engine.send("go")
        await until { $0.composer.streaming }
        XCTAssertFalse(engine.edit("a-u0", "changed"))
    }

    /// Ids the server holds for something else are not used again.
    func testMismatchedIdsAreNotSentAgain() async throws {
        await signIn()
        await openA()
        chats.refuse = (409, "send_mismatch")
        engine.send("one")
        await until { $0.transcript.messages.last.map(notSent) == true }
        engine.retry(engine.state.transcript.messages.last!.id)
        await replied()
        XCTAssertNotEqual(body(chats.posts[0])["replyId"] as? String, body(chats.posts[1])["replyId"] as? String)
    }

    /// S11: a chat deleted while it is made is deleted there too.
    func testANewChatDeletedWhileItIsMadeIsDeletedOnTheServer() async throws {
        await signIn()
        engine.open(nil)
        let gate = await held("create") { self.engine.send("never mind") }
        engine.delete(engine.state.openID!)
        XCTAssertNil(engine.state.openID)
        gate.signal()
        await eventually { self.count("DELETE /conversations/new1") == 1 }
        XCTAssertEqual(chats.posts.count, 0)
    }

    func testChoicesForTheNextNewChatStayWithIt() async throws {
        await signIn()
        engine.open(nil)
        let gate = await held("create") { self.engine.send("first") }
        engine.open(nil)
        engine.setWebSearch(true)
        engine.selectEffort("high")
        gate.signal()
        await eventually { self.chats.posts.count == 1 }
        XCTAssertEqual(count("PATCH /conversations/new1"), 0, "chosen for the next chat")
        XCTAssertEqual(engine.account?.draftWebSearch, true)
        XCTAssertEqual(engine.account?.draftEffort, "high")
    }

    func testASecondNewChatKeepsTheKnowledgeItWasMadeWith() async throws {
        await signIn()
        engine.open(nil)
        engine.setKnowledge([.init(id: "kb1", name: "Handbook")])
        let first = await held("create") { self.engine.send("first") }
        engine.open(nil)
        let second = await held("create") { self.engine.send("second") }
        first.signal()
        await eventually { self.chats.posts.count == 1 }
        second.signal()
        await eventually { self.chats.posts.count == 2 }
        await roundTrip()
        XCTAssertEqual(count("PATCH /conversations/new1"), 0)
        XCTAssertEqual(count("PATCH /conversations/new2"), 0, "nothing was chosen after it was sent")
    }

    func testWordsSpokenWhileANewChatIsMadeAreMarkedAsDictated() async throws {
        await signIn()
        fake.set { [chats] server in
            server.routes = { request in
                request.path.hasSuffix("/transcriptions") ? .json(#"{"text":"spoken"}"#) : chats.handle(request)
            }
        }
        engine.open(nil)
        let gate = await held("create") { self.engine.send("first") }
        let was = engine.state.openID!
        gate.signal()
        await replied()
        let file = URL(fileURLWithPath: dir + "/spoken.m4a")
        try Data("sound".utf8).write(to: file)
        let words = await engine.transcribe(file, type: "audio/mp4", chat: was)
        XCTAssertEqual(words, "spoken")
        engine.send("spoken")
        await eventually { self.chats.posts.count == 2 }
        XCTAssertEqual(body(chats.posts[1])["dictated"] as? Bool, true)
    }

    func testANameGivenBeforeTheChatExistsIsKept() async throws {
        var made: [[String]] = []
        configure = { $0.chatMade = { made.append([$0, $1]) } }
        make()
        await signIn()
        engine.open(nil)
        let gate = await held("create") { self.engine.send("hello") }
        let was = engine.state.openID!
        engine.rename(was, "My name")
        gate.signal()
        await replied()
        XCTAssertEqual(count("PATCH /conversations/new1"), 1)
        await until { $0.sidebar.chats.first?.title == "My name" }
        // The draft typed there can follow.
        XCTAssertEqual(made, [[was, "new1"]])
    }

    func testALateBranchPageDoesNotMoveTheUser() async throws {
        chats.put(.init(id: "a-other", parent: "a-u0", role: "assistant", text: "another answer", status: "done", unlisted: true), in: "a")
        await signIn()
        await openA()
        XCTAssertEqual(engine.state.transcript.messages.last?.branchCount, 2)
        let gate = await held("messages") { self.engine.showBranch("a-a0", 1) }
        engine.send("I moved on")
        await replied()
        // The reads that follow a reply are over: one ending later would drop the late page again.
        await eventually { self.engine.account?.chats["a"]?.reading == nil }
        gate.signal()
        await eventually { self.engine.account?.chats["a"]?.tree["a-other"] != nil }
        await roundTrip()
        XCTAssertEqual(texts, ["about apples", "Apples answer", "I moved on", "Hello world."])
    }

    /// S1: what did not arrive is handed back for the drafts.
    func testUnsentWordsAreHandedBack() async throws {
        var back: [UnsentText] = []
        configure = { $0.returnUnsent = { back += $0 } }
        make()
        await signIn()
        await openA()
        chats.refuse = (500, "internal")
        engine.send("keep me")
        await until { $0.transcript.messages.last.map(notSent) == true }
        // As the app asks on quit.
        XCTAssertEqual(engine.unsentTexts(), [UnsentText(chatID: "a", text: "keep me")])
        fake.endAll()
        engine.reload()
        await until { if case .setup(let s) = $0.phase { return s.problem == .signInEnded } else { return false } }
        XCTAssertEqual(back, [UnsentText(chatID: "a", text: "keep me")])
    }
}

// MARK: - Sign-in

@MainActor
final class SignInFixTests: LiveFixCase {
    private func holdRevoke() async -> (DispatchSemaphore, () -> Void) {
        let gate = DispatchSemaphore(value: 0)
        fake.set { $0.holdPath = "/auth/revoke"; $0.hold = gate }
        return (gate, {})
    }

    private var store: TokenStore { TokenStore(directory: dir + "/sign-in") }

    /// B3: once the new sign-in is kept, it is the one shown.
    func testCancellingAnAccountSwitchLateStillSwitches() async throws {
        await signIn()
        fake.set { $0.user = SignInAccount(id: "u2", username: "bea", name: "Bea", email: "bea@example.org") }
        engine.changeServer()
        engine.submitServer(fake.issuer)
        await until { if case .setup(let s) = $0.phase { return s.problem == .otherAccount } else { return false } }
        // The old sign-in's revoke is held: the new tokens are kept by now.
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            fake.set { $0.holdPath = "/auth/revoke"; $0.hold = gate; $0.held = { arrived.resume() } }
            // The refused sign-in was revoked before: this hold is the replaced one's.
            engine.switchAccount()
        }
        engine.cancelSignIn()
        fake.set { $0.hold = nil; $0.held = nil }
        gate.signal()
        await until { $0.phase == .signedIn && $0.account.name == "Bea" }
    }

    /// B4: signed out here before the server is asked, and finished at the next start.
    func testAQuitDuringSignOutDoesNotStaySignedIn() async throws {
        configure = { env in
            // Each engine its own session, as each launch of the app has.
            env.session = { try SignInSession(server: SignInDiscovery.serverAddress($0), store: $1, now: { Date() }) }
        }
        make()
        await signIn()
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            fake.set { $0.holdPath = "/auth/revoke"; $0.hold = gate; $0.held = { arrived.resume() } }
            engine.signOut()
        }
        XCTAssertNil(try store.entry(fake.issuer), "removed before the server answered")
        fake.set { $0.hold = nil; $0.held = nil }
        // "Quit" here: the next launch.
        make()
        if case .signedIn = engine.state.phase { XCTFail("still signed in") }
        engine.start()
        await eventually { self.fake.requests("/auth/revoke").count == 2 && self.preferences.values["leaving"] == nil }
        XCTAssertNil(try store.entry("leaving " + fake.issuer))
        gate.signal()
    }

    func testRemovedHereOnlyIsSaid() async throws {
        await signIn()
        fake.set { $0.revokeStatus = 500 }
        engine.signOut()
        await until { if case .setup(let s) = $0.phase { return s.problem == .removedHereOnly } else { return false } }
        XCTAssertNil(try store.entry(fake.issuer))
    }

    func testAFailedRemovalIsSaid() async throws {
        await signIn()
        let file = dir + "/sign-in/tokens.json"
        try FileManager.default.moveItem(atPath: file, toPath: file + ".held")
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: file + ".held")
        engine.signOut()
        await until { if case .setup(let s) = $0.phase { return s.problem == .signOutFailed } else { return false } }
        XCTAssertNotNil(preferences.values["leaving"], "tried again at the next start")
    }

    /// S9.
    func testSigningOutRemovesWhatWasKeptOfTheAccount() async throws {
        var forgotten = 0
        let pasted = dir + "/pasted"
        configure = { $0.pasted = pasted; $0.forgetAccount = { forgotten += 1 } }
        make()
        await signIn()
        for folder in [dir + "/downloads", pasted] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        engine.signOut()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/downloads"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pasted))
        XCTAssertEqual(forgotten, 1)
    }

    func testANotificationSaysWhoseItIs() async throws {
        chats.approvals = [["id": "n", "conversationId": "a", "conversationTitle": "Apples", "kind": "tool",
                            "createdAt": "2026-12-22T10:00:00.000Z", "title": "Run?", "notes": [], "facts": [], "risks": [], "fields": [], "actions": []]]
        await signIn()
        engine.open(nil)
        engine.account!.refreshApprovals(notify: "n")
        await eventually { !self.notices.isEmpty }
        XCTAssertEqual(notices.first?.account, engine.accountKey)
        XCTAssertFalse(engine.accountKey.isEmpty)
    }

    /// S10.
    func testCancelWhileCheckingStaysCancelled() async throws {
        let gate = DispatchSemaphore(value: 0)
        var asked = false, answered = false
        configure = { env in
            env.diagnose = { _ in
                await MainActor.run { asked = true }
                await withCheckedContinuation { done in
                    DispatchQueue.global().async { gate.wait(); done.resume() }
                }
                await MainActor.run { answered = true }
                return .badCertificate
            }
        }
        make()
        engine.submitServer("http://127.0.0.1:1")
        await eventually { asked }
        engine.cancelSetup()
        gate.signal()
        await eventually { answered }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(engine.state.phase, .setup(LiveSetup(address: "http://127.0.0.1:1")))
    }

    func testAnotherServerEndsTheSignInAtTheOneBefore() async throws {
        await signIn()
        let other = try FakeCerea(clock: TestClock())
        defer { other.stop() }
        other.set { [chats] in $0.routes = { chats.handle($0) }; $0.keepAlive = true }
        let first = fake!
        fake = other
        engine.changeServer()
        engine.submitServer(other.issuer)
        await until { $0.phase == .signedIn && $0.account.server == other.issuer }
        await eventually { first.liveSignIns == 0 }
        XCTAssertNil(try store.entry(first.issuer))
        fake = first
    }

    /// The certificate screen, with refusals as the system's check would make them.
    func testAnUntrustedCertificateIsAskedAboutAndAChangedOneRefused() async throws {
        await signIn()
        let trust = ServerTrust.shared(directory: dir + "/sign-in")
        let port = fake.port
        XCTAssertEqual(trust.evaluate(host: "127.0.0.1", port: port, systemAccepts: false, fingerprint: "aa"), .unknown)
        func certificate(_ state: LiveState) -> LiveCertificate? {
            if case .setup(let setup) = state.phase { return setup.certificate } else { return nil }
        }
        await until { certificate($0) != nil }
        XCTAssertEqual(certificate(engine.state), LiveCertificate(host: "127.0.0.1", port: port, fingerprint: "aa"))
        XCTAssertNil(trust.pin(host: "127.0.0.1", port: port), "never without the user's yes")
        engine.trustCertificate()
        await until { $0.phase == .signedIn }
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
        XCTAssertEqual(trust.evaluate(host: "127.0.0.1", port: port, systemAccepts: false, fingerprint: "bb"), .changed)
        await until { certificate($0) != nil }
        XCTAssertEqual(certificate(engine.state)?.previous, "aa")
        // Turned down: not asked again and again, and nothing is trusted.
        engine.cancelSetup()
        trust.evaluate(host: "127.0.0.1", port: port, systemAccepts: false, fingerprint: "bb")
        await roundTrip()
        XCTAssertEqual(engine.state.phase, .signedIn)
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
        // "Change Server…" removes the trust.
        engine.changeServer()
        engine.submitServer(fake.issuer)
        XCTAssertNil(trust.pin(host: "127.0.0.1", port: port))
        engine.cancelSignIn()
    }
}

// MARK: - Everything else

@MainActor
final class ChatFixTests: LiveFixCase {
    func testASettingSavedWhileTheSettingsAreReadStays() async throws {
        await signIn()
        await eventually { self.engine.account?.settings != nil }
        let gate = DispatchSemaphore(value: 0)
        let reads = Counter()
        fake.set { [chats] server in
            server.routes = { request in
                guard request.method == "GET", request.path.hasSuffix("/settings") else { return chats.handle(request) }
                guard reads.next() > 1 else {
                    gate.wait()
                    return .json("{}")
                }
                return .json(#"{"toolApprovalPolicy":"always-allow"}"#)
            }
        }
        engine.rereadChoices()
        await eventually { reads.value == 1 }
        engine.adopt(try JSONDecoder().decode(Settings.self, from: Data(#"{"toolApprovalPolicy":"always-allow"}"#.utf8)))
        gate.signal()
        await eventually { reads.value == 2 }
        await roundTrip()
        XCTAssertEqual(engine.account?.settings?.toolApprovalPolicy?.known, .alwaysAllow)
    }

    private func withPicture() {
        chats.add("p", title: "Pictures", turns: [])
        chats.put(.init(id: "p-u", parent: nil, role: "user", text: "look", status: nil,
                        files: [["fileId": "F", "versionId": "V", "name": "p.png", "mime": "image/png"]]), in: "p")
        chats.put(.init(id: "p-a", parent: "p-u", role: "assistant", text: "nice", status: "done"), in: "p")
    }

    private func picture(_ state: LiveState) -> LiveFile? {
        for block in state.transcript.messages.first?.blocks ?? [] {
            if case .images(let images) = block { return images.first }
        }
        return nil
    }

    /// S7.
    func testAThumbnailThatFailedOrWasLetGoIsAskedForAgain() async throws {
        withPicture()
        chats.imageFailures = 1
        await signIn()
        engine.open("p")
        await eventually({ self.picture(self.engine.state)?.thumbnail != nil }, each: { self.engine.dismissNotice() })
        engine.account!.thumbnails.removeAll()
        XCTAssertNil(picture(engine.state)?.thumbnail)
        await eventually({ self.picture(self.engine.state)?.thumbnail != nil }, each: { self.engine.dismissNotice() })
    }

    /// S8, and one download of a version at a time.
    func testFilesAreMarkedAndOneThatCannotBeIsNotOpened() async throws {
        struct Refused: Error {}
        var marked: [String] = [], refuse = false
        configure = { $0.quarantine = { if refuse { throw Refused() }; marked.append($0.lastPathComponent) } }
        make()
        withPicture()
        await signIn()
        engine.open("p")
        await until { $0.transcript.messages.count == 2 }
        let file = try XCTUnwrap(picture(engine.state))
        async let one = engine.fetch(file)
        async let two = engine.fetch(file)
        let both = await [one, two]
        XCTAssertEqual(both.compactMap { $0 }.count, 2)
        let saved = URL(fileURLWithPath: dir + "/saved.png")
        var done = await engine.save(file, to: saved)
        XCTAssertTrue(done)
        // What is saved where the user chose is marked before it takes its name.
        XCTAssertEqual(marked, ["p.png", "p.png", "saved.png.part"])
        let before = try Data(contentsOf: saved)
        refuse = true
        let opened = await engine.fetch(file)
        XCTAssertNil(opened)
        done = await engine.save(file, to: saved)
        XCTAssertFalse(done)
        XCTAssertEqual(try Data(contentsOf: saved), before, "the file that was there stays")
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path + ".part"))
        XCTAssertFalse(engine.write(Data("new".utf8), to: saved))
        XCTAssertEqual(try Data(contentsOf: saved), before)
        refuse = false
        XCTAssertTrue(engine.write(Data("new".utf8), to: saved))
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "new")
    }

    func testWakeAfterANetworkChangeReconnectsOnce() async throws {
        await signIn()
        engine.suspend()
        let before = fake.requests("/me").count
        engine.networkChanged()
        await roundTrip()
        XCTAssertEqual(fake.requests("/me").count, before, "asleep: nothing is opened")
        engine.resume()
        await eventually { self.fake.requests("/me").count > before }
    }

    func testAnAppInTheBackgroundDoesNotReadTheChat() async throws {
        await signIn()
        await openA()
        await roundTrip()
        engine.setActive(false)
        let before = count("GET /conversations/a")
        engine.account!.refreshShown()
        await roundTrip()
        XCTAssertEqual(count("GET /conversations/a"), before)
        engine.setActive(true)
        await eventually { self.count("GET /conversations/a") > before }
    }

    func testOldChatsAreLetGoButNeverOneWithUnsentWork() async throws {
        for i in 0..<30 { chats.add("x\(i)", title: "X\(i)", turns: []) }
        await signIn()
        await openA()
        chats.refuse = (500, "internal")
        engine.send("unsent")
        await until { $0.transcript.messages.last.map(notSent) == true }
        for i in 0..<30 {
            engine.open("x\(i)")
            await until { $0.openID == "x\(i)" && $0.transcript.phase == .ready }
        }
        XCTAssertLessThanOrEqual(engine.account!.chats.count, 20)
        XCTAssertNotNil(engine.account!.chats["a"])
    }

    func testAFailedReadOfApprovalsIsTriedAgain() async throws {
        chats.approvals = [["id": "r", "conversationId": "a", "messageId": "a-a0", "kind": "tool",
                            "createdAt": "2026-12-22T10:00:00.000Z", "title": "Run?", "notes": [], "facts": [], "risks": [], "fields": [], "actions": []]]
        chats.approvalFailures = 3
        await signIn()
        await until { $0.sidebar.chats.first?.mark == .waiting }
        await eventually { self.engine.account!.approvals.count == 1 }
    }

    func testAnAnsweredCardDoesNotOpenAgain() async throws {
        let ask: [String: Any] = ["id": "s", "conversationId": "a", "messageId": "a-a0", "kind": "tool",
                                  "createdAt": "2026-12-22T10:00:00.000Z", "title": "Run?", "notes": [], "facts": [], "risks": [], "fields": [],
                                  "actions": [["label": "Allow", "action": "accept"]]]
        chats.approvals = [ask]
        await signIn()
        await openA()
        await until { _ in self.engine.account!.approvals.count == 1 }
        engine.answer("s", action: "0", values: [:])
        await eventually { self.chats.answers.count == 1 }
        // A list made before the answer comes late.
        chats.approvals = [ask]
        engine.account!.refreshApprovals()
        await roundTrip()
        await roundTrip()
        XCTAssertEqual(engine.account!.approvals.count, 0)
    }

    func testAnArchivedChatIsNotListed() async throws {
        await signIn()
        chats.archived = ["b"]
        engine.rename("a", "Apricots")
        await until { $0.sidebar.chats.map(\.id) == ["a"] }
    }
}

// MARK: - Pure

final class FixRuleTests: XCTestCase {
    func testDraftsTakeBackAndFollow() {
        var drafts = Drafts()
        drafts.giveBack("lost", to: "a")
        XCTAssertEqual(drafts["a"], "lost")
        drafts.giveBack("lost", to: "a")
        XCTAssertEqual(drafts["a"], "lost")
        drafts.giveBack("also", to: "a")
        XCTAssertEqual(drafts["a"], "lost\n\nalso")
        drafts["new-1"] = "typed"
        drafts.moved("new-1", to: "c1")
        XCTAssertEqual([drafts["c1"], drafts["new-1"]], ["typed", ""])
    }

    @MainActor
    func testFileNamesFitInBytes() {
        let name = ChatEngine.fileName(String(repeating: "è", count: 300) + ".pdf")
        XCTAssertLessThanOrEqual(name.utf8.count, 200)
        XCTAssertTrue(name.hasSuffix("è.pdf"))
    }

    func testAPageNeedsEveryLayer() {
        XCTAssertTrue(SealedPolicy.canSeal(webRTCSwitch: true, hostList: true))
        XCTAssertFalse(SealedPolicy.canSeal(webRTCSwitch: false, hostList: true))
        XCTAssertFalse(SealedPolicy.canSeal(webRTCSwitch: true, hostList: false))
    }

    func testTheSystemsCheckComesFirstAndOnlyThePinnedCertificatePasses() throws {
        XCTAssertEqual(ServerTrust.decide(systemAccepts: true, shown: "b", pinned: "a"), .system)
        XCTAssertEqual(ServerTrust.decide(systemAccepts: false, shown: "a", pinned: nil), .unknown)
        XCTAssertEqual(ServerTrust.decide(systemAccepts: false, shown: "a", pinned: "a"), .pinned)
        XCTAssertEqual(ServerTrust.decide(systemAccepts: false, shown: "b", pinned: "a"), .changed)
    }

    func testAPinIsForOneHostAndPortAndKeptPrivately() throws {
        let dir = NSTemporaryDirectory() + "cereatrust-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let trust = ServerTrust(directory: dir + "/sign-in")
        try trust.trust(host: "Chat.example.org", port: 443, fingerprint: "a")
        XCTAssertEqual(trust.pin(host: "chat.example.org", port: 443), "a")
        XCTAssertNil(trust.pin(host: "chat.example.org", port: 8443))
        XCTAssertNil(trust.pin(host: "other.example.org", port: 443))
        XCTAssertEqual(ServerTrust(directory: dir + "/sign-in").pin(host: "chat.example.org", port: 443), "a")
        let mode = try FileManager.default.attributesOfItem(atPath: dir + "/sign-in/certificates.json")[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o600)
        XCTAssertNil(trust.takeRefusal(host: "chat.example.org", port: 443))
        trust.evaluate(host: "chat.example.org", port: 443, systemAccepts: false, fingerprint: "b")
        XCTAssertEqual(trust.takeRefusal(host: "chat.example.org", port: 443)?.previous, "a")
        try trust.forget(host: "chat.example.org", port: 443)
        XCTAssertNil(trust.pin(host: "chat.example.org", port: 443))
        XCTAssertEqual(ServerTrust.shown(String(repeating: "ab", count: 32)).split(separator: "\n").count, 2)
    }

    private func reply(_ updates: [ReplyUpdate] = [], parts: [MessagePart] = [], status: ReplyStatus = .done) -> Message {
        var message = Message(id: "r", role: .assistant, parts: parts, status: status)
        message.updates = updates
        return message
    }

    private func blocks(_ builder: TranscriptBuilder, _ message: Message) -> [LiveBlock] {
        builder.messages(tree: MessageTree([message]), path: [message]).first?.blocks ?? []
    }

    private func run(_ subtype: String, after: Int = 0, id: String, _ payload: [String: JSONValue]) -> ReplyUpdate {
        ReplyUpdate(type: "codeExecution", subtype: subtype, id: id, afterPart: after, payload: .object(payload))
    }

    private func madeFile(_ name: String, version: String? = nil, uploaded: Bool? = nil) -> JSONValue {
        var out: [String: JSONValue] = ["name": .string(name), "size": .number(10)]
        if let version { out["fileId"] = .string("f-" + name); out["versionId"] = .string(version) }
        if let uploaded { out["uploaded"] = .bool(uploaded) }
        return .object(out)
    }

    /// What `doc_create` and the other tools make comes with `codeExecution`, not with `file`.
    func testAFileAToolMadeHasOneCardWhereItWasMadeLast() {
        let parts = ["one", "two"].enumerated().map { MessagePart(id: "p\($0.offset)", type: .text, text: $0.element) }
        var message = reply([
            run("outputs", after: 1, id: "a", ["runKey": .string("a"), "files": .array([madeFile("x.docx", version: "v")])]),
            run("outputs", after: 2, id: "b", ["runKey": .string("b"), "files": .array([
                madeFile("x.docx", version: "v"), madeFile("chart.png", version: "c"), madeFile("lost.csv", uploaded: false)])]),
        ], parts: parts)
        message.files = [MessageFile(fileId: "f-x.docx", versionId: "v", name: "x.docx", mime: "a/b", size: 10, available: true,
                                     withheld: nil, pages: nil, durationSeconds: nil, extractionError: nil)]
        let shown = blocks(TranscriptBuilder(), message)
        guard shown.count == 4, case .images(let pictures) = shown[2], case .files(let files) = shown[3] else {
            return XCTFail("\(shown)")
        }
        XCTAssertEqual(Array(shown.prefix(2)), [LiveBlock.markdown("one"), LiveBlock.markdown("two")])
        XCTAssertEqual(pictures.map { $0.name }, ["chart.png"])
        XCTAssertEqual(files.map { $0.name }, ["x.docx", "lost.csv"])
        XCTAssertEqual(files[0].ref?.versionID, "v")
        XCTAssertEqual(files[0].id, "v/2", "the same version with other content is shown anew")
        XCTAssertNil(files[1].ref, "never kept by the server")
    }

    /// The run's row stands for its call, with the files after it.
    func testAPythonRunHasOneRow() {
        let call = ReplyUpdate(type: "tool", subtype: "call", id: "t", afterPart: 0, payload: .object([
            "uuid": .string("t"), "call": .object(["name": .string("execute_code"), "parameters": .object(["code": .string("1")])])]))
        let shown = blocks(TranscriptBuilder(), reply([
            call,
            run("request", id: "e", ["executionId": .string("e"), "toolUuid": .string("t"), "code": .string("1")]),
            run("resolved", id: "e", ["executionId": .string("e"), "files": .array([madeFile("a.csv", version: "v")]),
                                      "outcome": .object(["ok": .bool(true), "stdout": .string("hi"), "stderr": .string("")])]),
        ]))
        guard shown.count == 2, case .tool(let tool) = shown[0], case .files(let files) = shown[1] else { return XCTFail("\(shown)") }
        XCTAssertEqual([tool.name, tool.arguments, tool.result], ["python", "1", "hi"])
        XCTAssertEqual(files.map(\.name), ["a.csv"])
    }

    func testCompactionSaysHowItStands() {
        func update(_ status: String) -> ReplyUpdate {
            ReplyUpdate(type: "compaction", id: "c", afterPart: 0, payload: .object(["status": .string(status)]))
        }
        XCTAssertEqual(blocks(TranscriptBuilder(), reply([update("running")], status: .running)), [.compaction(running: true)])
        XCTAssertEqual(blocks(TranscriptBuilder(), reply([update("done")])), [.compaction(running: false)])
        XCTAssertEqual(blocks(TranscriptBuilder(), reply([update("running")])), [], "a run that stopped half way")
        XCTAssertEqual(blocks(TranscriptBuilder(), reply([update("failed")])), [])
    }

    func testAnArtifactHasItsCardWhileItIsWritten() throws {
        let draft = try decodeJSON(ReplyDraft.self, from: Data("""
            {"type":"artifactDraft","id":"d","artifactDraft":{"toolCallId":"t","title":"Page","artifactType":"html","content":"<h1>"}}
            """.utf8))
        var builder = TranscriptBuilder()
        builder.drafts = ["r": [draft]]
        XCTAssertEqual(blocks(builder, reply(status: .running)),
                       [.artifact(LiveArtifact(id: "r/draft-d", identifier: "", version: -1, title: "Page", kind: "html", content: "<h1>", complete: false))])
        XCTAssertEqual(blocks(builder, reply()), [])
    }

    func testPartEditsAreGatheredAsTheyArrive() {
        var fold = ReplyFold()
        for (event, data) in [("partStart", #"{"index":0,"part":{"type":"artifact","id":"p0","identifier":"x","operation":"update"}}"#),
                              ("partEdit", #"{"id":"p0","edit":{"old":"a","new":"b"}}"#),
                              ("partEdit", #"{"id":"p0","edit":{"old":"c","new":"d"}}"#)] {
            XCTAssertEqual(fold.apply(ServerSentEvent(event: event, data: data)), .changed)
        }
        XCTAssertEqual(fold.parts.first?.edits, [TextEdit(old: "a", new: "b"), TextEdit(old: "c", new: "d")])
    }

    func testTheAskersNameShowsOnceAndAConnectorIsNoWarning() throws {
        let ask = try decodeJSON(Approval.self, from: Data("""
            {"id":"q","conversationId":"a","conversationTitle":"t","kind":"tool","createdAt":"2026-12-22T10:00:00.000Z",
             "title":"Use agent_start","tool":"agent_start","risks":[{"id":"connector","label":"Connector"},{"id":"deletes","label":"Deletes"}],
             "notes":[],"facts":[],"fields":[],"actions":[]}
            """.utf8))
        let card = TranscriptBuilder().live(ask)
        XCTAssertNil(card.source)
        XCTAssertEqual(card.risks, [LiveRisk("Connector", warns: false), LiveRisk("Deletes")])
        var other = card
        other.askedBy = "Subagent Scout"
        XCTAssertEqual(other.source, "Subagent Scout")
    }
}

final class SettingsTests: APITestCase {
    func testSettingsAreChangedWithoutBeingReadBack() async throws {
        let seen = Box<String>()
        routes { r in
            guard r.route == "/settings" else { return nil }
            seen.add(r.headers["prefer"] ?? "")
            return FakeCerea.Reply(status: 204, headers: ["Preference-Applied: return=minimal"])
        }
        var patch = SettingsPatch()
        patch.setMemory(true)
        try await client.setSettings(patch)
        XCTAssertEqual(seen.all, ["return=minimal"])
    }
}
#endif
