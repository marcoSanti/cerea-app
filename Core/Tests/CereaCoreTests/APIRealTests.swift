#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// The client against a real Cerea, only through `scripts/real-server/run.mjs`, which seeds it and
/// sends through the web interface's route.
final class APIRealTests: XCTestCase {
    private struct Seed: Decodable {
        struct Turn: Decodable { var userMessageId: String; var assistantMessageId: String }
        var main: String, filed: String, tagged: String, spare: [String], again: String
        var turns: [Turn]
        var notesBytes: Int
    }
    private struct Started: Decodable { var userMessageId: String; var assistantMessageId: String; var text: String }
    private struct Cut: Decodable { var cut: Int }

    private var control: URL!

    private func ask<T: Decodable>(_ action: String, _ body: [String: String] = [:]) async throws -> T {
        var request = URLRequest(url: control.appendingPathComponent(action))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.timeoutInterval = 300
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func signIn(_ session: SignInSession) async throws {
        let listener = try LoopbackReturn()
        defer { listener.cancel() }
        let attempt = try await session.start(appName: "Cerea core test", deviceName: "Test computer",
                                              redirectURI: listener.redirectURI)
        listener.expect(state: attempt.state)
        let browser = Process()
        browser.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEREA_SIGNIN_BROWSER"] ?? "")
        browser.arguments = [attempt.url.absoluteString, "allow"]
        try browser.run()
        try await session.finish(attempt, try await listener.result())
        browser.waitUntilExit()
    }

    func testTheClientAgainstARealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["CEREA_API_SERVER"].flatMap(URL.init(string:)),
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("run through scripts/real-server/run.mjs")
        }
        self.control = control
        let watchdog = Watchdog(name, seconds: 420)
        defer { watchdog.stop() }
        let dir = NSTemporaryDirectory() + "cereaapi-real-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let session = try SignInSession.shared(server: address, store: TokenStore(directory: dir + "/sign-in"))
        try await signIn(session)
        let client = CereaClient(session: session)

        // me, models, settings
        let me = try await client.me()
        print("real: me \(me.version ?? "?"), features on \(me.features.filter(\.value).keys.sorted())")
        XCTAssertNotNil(me.limits?.maxAttachmentBytes)
        let models = try await client.models()
        XCTAssertFalse(models.items.isEmpty)
        let one = try await client.model(id: "test-org/test-model")
        XCTAssertEqual(one?.id, "test-org/test-model")
        var patch = SettingsPatch()
        patch.setInstructions("Be brief.")
        patch.setLanguage("it")
        var settings = try await client.changeSettings(patch)
        XCTAssertEqual(settings.instructions, "Be brief.")
        XCTAssertEqual(settings.language, "it")
        var clear = SettingsPatch()
        clear.setInstructions(nil)
        _ = try await client.changeSettings(clear)
        settings = try await client.settings()
        XCTAssertEqual(settings.instructions ?? "", "")
        XCTAssertEqual(settings.language, "it")
        print("real: models \(models.items.count), settings patched and read")

        let seed: Seed = try await ask("seed")

        // The list: paged, searched.
        let pager = CursorPager<ConversationSummary> { try await client.conversations(cursor: $0, limit: 2) }
        var all: [ConversationSummary] = []
        repeat { all = try await pager.loadMore() } while await pager.hasMore
        XCTAssertEqual(Set(all.map(\.id)), Set([seed.main, seed.filed, seed.tagged] + seed.spare))
        XCTAssertEqual(all.count, 6)
        let found = try await client.conversations(search: "marmalade")
        XCTAssertEqual(found.items.map(\.id), [seed.main])
        XCTAssertNotNil(found.items.first?.snippet)
        let titles = try await client.conversations(search: "marmalade", content: false)
        XCTAssertTrue(titles.items.isEmpty)
        let again = try await pager.refresh()
        XCTAssertEqual(again.count, 6)
        print("real: listed 6 conversations in pages of 2, search found 1 by text")

        // Messages: pages, tree, branches.
        var tree = MessageTree()
        var cursor: String?
        var pages = 0
        repeat {
            let page = try await client.messages(conversation: seed.main, cursor: cursor, limit: 2)
            tree.insert(page.items)
            cursor = page.nextCursor
            pages += 1
        } while cursor != nil
        XCTAssertEqual(tree.count, 8)
        let last = seed.turns[2].assistantMessageId
        XCTAssertEqual(tree.position(of: last)?.count, 2)
        XCTAssertEqual(tree.sibling(of: last, offset: 1), seed.again)
        XCTAssertEqual(tree.defaultLeaf(), seed.again)
        XCTAssertTrue(tree.path(to: last).complete)
        XCTAssertEqual(tree.path(to: last).messages.count, 7)
        XCTAssertEqual(tree[last]?.parts.first?.text, "Answer number 3 about marmalade.")
        XCTAssertEqual(tree[last]?.status, Open(.done))
        let branch = try await client.messages(conversation: seed.main, leaf: last, limit: 100)
        XCTAssertEqual(branch.items.map(\.id), tree.path(to: last).messages.reversed().map(\.id))
        print("real: \(tree.count) messages in \(pages) pages, 2 siblings, branch by leaf")

        // Parts of an artifact and reasoning, as the real parser gives them.
        let tagged = try await client.messages(conversation: seed.tagged)
        let answer = try XCTUnwrap(tagged.items.first { $0.role == .assistant })
        print("real: tagged reply parts \(answer.parts.map(\.type.raw)), updates \(answer.updates.map(\.type.raw))")
        XCTAssertTrue(answer.parts.contains { $0.type == .reasoning })
        XCTAssertTrue(answer.parts.contains { $0.type == .artifact && $0.identifier == "a1" })

        // Rename, settings of one conversation, archive, delete, cost, title, the small lists.
        var opened = try await client.conversation(seed.main)
        XCTAssertEqual(opened.id, seed.main)
        opened = try await client.rename(conversation: seed.main, title: "Marmellata")
        XCTAssertEqual(opened.title, "Marmellata")
        XCTAssertEqual(opened.titleByUser, true)
        var change = ConversationPatch()
        change.setWebSearch(true)
        change.setReasoningEffort(nil)
        change.setProject(nil)
        opened = try await client.change(conversation: seed.main, change)
        XCTAssertEqual(opened.webSearch, true)
        let kept = try await client.conversation(seed.main)
        XCTAssertEqual(kept.title, "Marmellata")
        do {
            _ = try await client.regenerateTitle(conversation: seed.main)
            XCTFail("a typed title is kept")
        } catch { XCTAssertEqual((error as? APIError)?.code, Open(.conflict)) }
        _ = try await client.setArchived(conversation: seed.spare[0], true)
        let archived = try await client.conversations(archived: true)
        XCTAssertEqual(archived.items.map(\.id), [seed.spare[0]])
        try await client.delete(conversation: seed.spare[1])
        do {
            _ = try await client.conversation(seed.spare[1])
            XCTFail("deleted")
        } catch {
            XCTAssertEqual((error as? APIError)?.code, Open(.not_found))
            XCTAssertNotNil((error as? APIError)?.requestID)
        }
        do {
            _ = try await client.messages(conversation: seed.main, cursor: "bm9wZQ")
            XCTFail("a bad cursor")
        } catch { XCTAssertEqual((error as? APIError)?.code, Open(.invalid_cursor)) }
        let cost = try await client.cost(conversation: seed.main, message: last)
        _ = try await client.toolUpdates(conversation: seed.main, message: last)
        let connectors = try await client.connectors()
        let projects = try await client.projects()
        let custom = try await client.customModels()
        let approvals = try await client.approvals()
        let tasks = try await client.tasks(conversation: seed.main)
        let subAgents = try await client.subAgents(conversation: seed.main)
        let readers = try await client.documentReaders()
        let accounts = try await client.billingAccounts()
        print("real: cost available \(cost.available); connectors \(connectors.items.count), projects \(projects.items.count), custom models \(custom.items.count), approvals \(approvals.items.count), tasks \(tasks.items.count), sub-agents \(subAgents.items.count), readers \(readers.items.count), accounts \(accounts.items.count)")

        try await files(client, seed, dir)
        try await uploads(client, dir)

        do {
            let words = try await client.transcribe(audio: Self.wave, fileName: "a.wav", type: "audio/wav")
            print("real: transcription answered \(words.count) characters")
        } catch let error as APIError {
            print("real: transcription refused: \(error)")
        }

        try await live(client, seed)
        _ = try await session.signOut()
    }

    /// A tenth of a second of silence.
    private static var wave: Data {
        var data = Data("RIFF".utf8)
        func add(_ value: UInt32, _ bytes: Int) { for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
        add(36 + 3200, 4); data.append(Data("WAVEfmt ".utf8))
        add(16, 4); add(1, 2); add(1, 2); add(16000, 4); add(32000, 4); add(2, 2); add(16, 2)
        data.append(Data("data".utf8)); add(3200, 4); data.append(Data(count: 3200))
        return data
    }

    private func files(_ client: CereaClient, _ seed: Seed, _ dir: String) async throws {
        let page = try await client.files(conversation: seed.filed)
        XCTAssertEqual(page.items.map(\.name).sorted(), ["dot.png", "notes.txt"])
        let notes = try XCTUnwrap(page.items.first { $0.name == "notes.txt" })
        let version = try XCTUnwrap(notes.current)
        XCTAssertEqual(version.size, seed.notesBytes)
        let single = try await client.file(conversation: seed.filed, file: notes.id)
        XCTAssertEqual(single.id, notes.id)

        let ref = FileVersionRef(conversationID: seed.filed, fileID: notes.id, versionID: version.id)
        let destination = URL(fileURLWithPath: dir + "/notes.txt")
        let pieces = Counter()
        let etag = try await client.download(ref, to: destination, pieceBytes: 3000) { _, _ in _ = pieces.next() }
        let whole = try Data(contentsOf: destination)
        XCTAssertEqual(whole.count, seed.notesBytes)
        XCTAssertGreaterThan(pieces.value, 1)
        XCTAssertNotNil(etag)
        let unchanged = try await client.download(ref, to: destination, ifNoneMatch: etag)
        XCTAssertEqual(unchanged, etag)
        XCTAssertEqual(try Data(contentsOf: destination), whole)
        // Half is held already.
        let other = URL(fileURLWithPath: dir + "/resumed.txt")
        try whole.prefix(4000).write(to: other.appendingPathExtension("part"))
        try XCTUnwrap(etag).write(to: other.appendingPathExtension("part-etag"), atomically: true, encoding: .utf8)
        try await client.download(ref, to: other)
        XCTAssertEqual(try Data(contentsOf: other), whole)

        let image = try XCTUnwrap(page.items.first { $0.name == "dot.png" })
        let picture = try XCTUnwrap(image.current)
        let cache = ByteCache()
        let thumb = try await client.thumbnail(FileVersionRef(conversationID: seed.filed, fileID: image.id, versionID: picture.id),
                                               size: .small, contentKey: picture.contentKey, cache: cache)
        XCTAssertFalse(thumb.isEmpty)
        print("real: files listed, \(whole.count) bytes downloaded in \(pieces.value) ranges, 304, resumed from 4000, thumbnail \(thumb.count) bytes")

        let messages = try await client.messages(conversation: seed.filed)
        let attached = messages.items.flatMap(\.files)
        XCTAssertEqual(attached.map(\.name).sorted(), ["dot.png", "notes.txt"])
        XCTAssertEqual(attached.first { $0.name == "notes.txt" }?.fileId, notes.id)
    }

    private func uploads(_ client: CereaClient, _ dir: String) async throws {
        let data = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 % 26 + 97) })
        let file = URL(fileURLWithPath: dir + "/big.txt")
        try data.write(to: file)
        let seen = Box<Int>()
        let done = try await client.upload(file: file, name: "grande è.txt", type: "text/plain", pieceBytes: 250_000, progress: { sent, _ in
            seen.add(sent)
        })
        XCTAssertEqual(done.size, data.count)
        XCTAssertEqual(done.offset, data.count)
        XCTAssertEqual(done.name, "grande è.txt")
        XCTAssertEqual(seen.all, [0, 250_000, 500_000, 600_000])

        // Part of one, then the rest, then one removed.
        let id = try await client.createUpload(name: "half.txt", type: "text/plain", size: data.count)
        let after = try await client.appendUpload(id, offset: 0, bytes: data.prefix(100_000))
        XCTAssertEqual(after, 100_000)
        let offset = try await client.uploadOffset(id)
        XCTAssertEqual(offset, 100_000)
        do {
            _ = try await client.appendUpload(id, offset: 5, bytes: data.prefix(10))
            XCTFail("wrong offset")
        } catch { XCTAssertEqual((error as? APIError)?.status, 409) }
        let resumed = try await client.upload(file: file, name: "half.txt", type: "text/plain", resuming: id)
        XCTAssertEqual(resumed.offset, data.count)
        try await client.cancelUpload(id)
        do {
            _ = try await client.upload(id)
            XCTFail("removed")
        } catch { XCTAssertEqual((error as? APIError)?.status, 404) }
        print("real: uploaded \(data.count) bytes (\(done.state.raw)), resumed from 100000, 409 on a wrong offset, cancelled")
    }

    private func live(_ client: CereaClient, _ seed: Seed) async throws {
        let feed = FeedFollower(client: client)
        let events = Box<FeedEvent>()
        let gotSnapshot = expectation(description: "snapshot")
        gotSnapshot.assertForOverFulfill = false
        let watching = Task {
            for await update in feed.updates() {
                events.add(update.event)
                if update.event == .snapshot { gotSnapshot.fulfill() }
            }
        }
        defer { watching.cancel() }
        await fulfillment(of: [gotSnapshot], timeout: 30)

        let chat = seed.spare[2]
        let before = try await client.messages(conversation: chat)
        let parent = try XCTUnwrap(before.items.first { $0.role == .assistant })
        let began = Date()
        let started: Started = try await ask("reply", ["conversationId": chat, "parentId": parent.id])
        var found: Message?
        for _ in 0..<200 where found == nil {
            found = try? await client.message(conversation: chat, id: started.assistantMessageId)
            if found == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        let message = try XCTUnwrap(found, "the reply was not listed")
        print("real: reply listed as \(message.status?.raw ?? "-"), event number \(message.eventNumber ?? -1)")
        XCTAssertTrue(message.isUnfinished)

        var states = 0, cuts = 0, reconnects = 0
        var first: TimeInterval?
        var last: ReplySnapshot?
        var second: Task<ReplySnapshot?, Never>?
        var shown = ""
        for await state in ReplyFollower(client: client, conversationID: chat, message: message).states() {
            states += 1
            last = state
            if state.phase == .reconnecting { reconnects += 1 }
            let text = state.parts.first { $0.type == .text }?.text ?? ""
            if first == nil, !text.isEmpty { first = Date().timeIntervalSince(began) }
            // What is shown only grows, over cuts too.
            XCTAssertTrue(text.hasPrefix(shown), "the text shrank after \(shown.count) to \(text.count)")
            shown = text
            if cuts == 0 ? text.contains("tok-15 ") : cuts == 1 && text.contains("tok-45 ") {
                cuts += 1
                let cut: Cut = try await ask("cut")
                print("real: cut \(cut.cut) connections at \(text.count) characters, event \(state.lastEventNumber)")
                if cuts == 2 {
                    // A second reader that joins in the middle, with a number to resume from.
                    let now = try await client.message(conversation: chat, id: started.assistantMessageId)
                    print("real: second reader joins at event \(now.eventNumber ?? -1)")
                    second = Task {
                        var last: ReplySnapshot?
                        for await state in ReplyFollower(client: client, conversationID: chat, message: now).states() { last = state }
                        return last
                    }
                }
            }
        }
        let seconds = Date().timeIntervalSince(began)
        XCTAssertEqual(last?.phase, .finished(Open(.done)))
        XCTAssertEqual(last?.parts.first { $0.type == .text }?.text, started.text)
        XCTAssertEqual(last?.parts.first { $0.type == .reasoning }?.text, "Thinking slowly. ")
        XCTAssertEqual(cuts, 2)
        let joined = await second?.value
        XCTAssertEqual(joined?.parts.map(\.text), last?.parts.map(\.text))
        let stored = try await client.message(conversation: chat, id: started.assistantMessageId)
        XCTAssertEqual(stored.parts.map(\.text), last?.parts.map(\.text))
        XCTAssertEqual(stored.parts.map(\.type), last?.parts.map(\.type))
        XCTAssertGreaterThan(reconnects, 0)
        print(String(format: "real: followed to done in %.1f s, first text after %.2f s, %d states (%.0f a second), %d said reconnecting",
                     seconds, first ?? -1, states, Double(states) / seconds, reconnects))

        // The feed: the reply running and done, and a rename.
        _ = try await client.rename(conversation: chat, title: "Seguita")
        for _ in 0..<300 {
            if events.all.contains(.conversation(id: chat, change: Open(.renamed))),
               events.all.contains(where: { if case .reply(let r) = $0 { return r.state == .done } else { return false } }) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let seen = events.all
        let replyStates = seen.compactMap { if case .reply(let r) = $0, r.messageId == started.assistantMessageId { return r.state.raw } else { return nil } }
        print("real: feed saw \(seen.count) events; this reply: \(replyStates); renamed: \(seen.contains(.conversation(id: chat, change: Open(.renamed)))); snapshots \(seen.filter { $0 == .snapshot }.count), disconnected \(seen.filter { $0 == .disconnected }.count)")
        XCTAssertTrue(replyStates.contains("done") || seen.filter { $0 == .snapshot }.count > 1)
        XCTAssertTrue(seen.contains(.conversation(id: chat, change: Open(.renamed))))
    }
}
#endif
