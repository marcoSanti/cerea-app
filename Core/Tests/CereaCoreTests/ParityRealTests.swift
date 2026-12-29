#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// What a user does in the web interface, done through the app's engine and page models against a
/// real Cerea. Only through `scripts/real-server/run.mjs --parity`; the coding agent part also
/// needs `--agent`.
@MainActor
class ParityRealCase: XCTestCase {
    var control: URL!
    var server = ""
    /// "real": the server's own document service made the files. "stand-in": its test double.
    var documents = ""
    var dir = ""
    var chat: ChatEngine!
    var notified: [LiveNotification] = []
    private var watchdog: Watchdog?
    private var began = Date()

    struct TimedOut: Error {}

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["CEREA_API_SERVER"],
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)),
              let documents = environment["CEREA_API_DOCUMENTS"] else {
            throw XCTSkip("run through scripts/real-server/run.mjs --parity")
        }
        server = address
        self.control = control
        self.documents = documents
        began = Date()
        watchdog = Watchdog(name, seconds: 420)
        dir = NSTemporaryDirectory() + "cereaparity-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        watchdog?.stop()
        chat?.suspend()
        chat = nil
        if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) }
    }

    // MARK: The server's controls

    @discardableResult
    func ask(_ action: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: control.appendingPathComponent(action))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, action)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// What the stand-in model answers next, in every chat.
    func says(_ words: String, title: String = "A parity walk") async throws {
        try await ask("scenario", ["key": "default", "scenario": [
            "content": [words], "nonStreamContent": title, "finishReason": "stop",
        ]])
    }

    /// The model calls one tool, then says `words`.
    func calls(_ tool: String, _ arguments: [String: Any], then words: String) async throws {
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        try await ask("scenario", ["key": "default", "scenario": [
            "content": [words], "nonStreamContent": "A parity walk", "finishReason": "tool_calls",
            "toolCalls": [["id": "call-\(UUID().uuidString.prefix(8))", "name": tool, "arguments": encoded]],
        ]])
    }

    // MARK: The app

    func wait(_ what: String, _ seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line,
              _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !check() {
            if Date() > end {
                XCTFail("waited \(Int(seconds)) s for: \(what); notice \(String(describing: chat?.state.notice)), "
                    + "last \(String(describing: chat?.state.transcript.messages.last))", file: file, line: line)
                throw TimedOut()
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        step(what)
    }

    func step(_ what: String) {
        print(String(format: "parity: %5.1f s  ", Date().timeIntervalSince(began)) + what)
    }

    func launch() {
        var live = LiveEnvironment(directory: dir, downloads: dir + "/downloads", deviceName: "Test computer",
                                   preferences: MemoryPreferences()) { url in
            let browser = Process()
            browser.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEREA_SIGNIN_BROWSER"] ?? "")
            browser.arguments = [url.absoluteString, "allow"]
            try? browser.run()
        }
        live.appName = "Cerea core test"
        live.notify = { [unowned self] in notified.append($0) }
        chat = ChatEngine(environment: live)
    }

    private static var signIns = 0

    /// The server allows a person 20 sign-ins a minute, and every test signs in: it is started anew,
    /// which forgets the count, before there have been that many (one sign-in counts twice).
    func pace() async throws {
        Self.signIns += 1
        if Self.signIns % 8 == 0 { try await ask("restart") }
    }

    /// Signed in, as the app is after its first run.
    @discardableResult
    func signIn() async throws -> PageContext {
        try await pace()
        launch()
        chat.submitServer(server)
        try await wait("signed in", 60) {
            chat.state.phase == .signedIn && chat.state.sidebar.phase == .loaded && !chat.state.composer.models.isEmpty
        }
        let context = try XCTUnwrap(chat.pages)
        let revision = Self.serverRevision
        try await wait("what the server offers is known") { context.revision >= revision && !context.features.isEmpty }
        return context
    }

    /// 2 for Cerea 0.98.0; `CEREA_API_REVISION=1` says that the checkout is a 0.97.0.
    static let serverRevision = Int(ProcessInfo.processInfo.environment["CEREA_API_REVISION"] ?? "") ?? 2

    var messages: [LiveMessage] { chat.state.transcript.messages }
    var lastBlocks: [LiveBlock] { messages.last { $0.role == .assistant }?.blocks ?? [] }

    func text(_ message: LiveMessage?) -> String {
        (message?.blocks ?? []).compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
    }

    var reply: String { text(messages.last { $0.role == .assistant }) }

    /// Sends in the open chat (or a new one) and waits for the reply to end, saying yes to what asks.
    func send(_ message: String, expecting: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertTrue(chat.send(message), "sent: \(message)", file: file, line: line)
        var answered: Set<String> = []
        try await wait("answered \(message)", 60, file: file, line: line) {
            for block in lastBlocks {
                if case .ask(let card) = block, card.status == .open, !answered.contains(card.id),
                   let allow = card.actions.first(where: { $0.role == .primary }) {
                    answered.insert(card.id)
                    chat.answer(card.id, action: allow.id, values: [:])
                }
            }
            return !chat.state.composer.streaming && messages.last?.role == .assistant && reply.contains(expecting)
        }
    }

    /// The files under the last reply, as the cards show them.
    var cards: [LiveFile] {
        lastBlocks.flatMap { block -> [LiveFile] in
            switch block {
            case .files(let files), .images(let files): files
            default: []
            }
        }
    }

    var toolResults: String {
        lastBlocks.compactMap { if case .tool(let tool) = $0 { "\(tool.name) \(tool.state) \(tool.result ?? "")" } else { nil } }
            .joined(separator: "\n")
    }

    // MARK: Office files

    /// The names inside a zip container (an Office file), read with the system's unzip.
    func entries(of file: URL) throws -> [String] {
        String(decoding: try run("/usr/bin/unzip", ["-Z1", file.path]), as: UTF8.self).split(separator: "\n").map(String.init)
    }

    func part(_ name: String, of file: URL) throws -> String {
        // unzip reads [ ] as a pattern.
        String(decoding: try run("/usr/bin/unzip", ["-p", file.path, name.replacingOccurrences(of: "[", with: "[[]")]), as: UTF8.self)
    }

    private func run(_ path: String, _ arguments: [String]) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    /// A whole docx with `words` in its text; with the stand-in, what the stand-in makes.
    func checkDocx(_ file: URL, holds words: [String], _ line: UInt = #line) throws {
        let data = try Data(contentsOf: file)
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4b, 0x03, 0x04], "a zip container", line: line)
        guard documents == "real" else { return }
        let names = try entries(of: file)
        XCTAssertTrue(names.contains("[Content_Types].xml") && names.contains("word/document.xml"), "\(names)", line: line)
        XCTAssertTrue(try part("[Content_Types].xml", of: file).contains("wordprocessingml.document.main+xml"), line: line)
        let body = try part("word/document.xml", of: file)
        for word in words { XCTAssertTrue(body.contains(word), "\(word) in the document: \(body.suffix(1500))", line: line) }
    }
}

/// a. A file the assistant makes with the server's document tool.
@MainActor
final class ParityRealATests: ParityRealCase {
    func testAWordFileMadeByTheAssistantIsACardThatOpensAsWord() async throws {
        try await signIn()
        let spec: [String: Any] = ["title": "Quarterly sales", "blocks": [
            ["type": "heading", "level": 1, "text": "Quarterly sales"],
            ["type": "paragraph", "text": "Marmalade sold well."],
            ["type": "table", "header": ["Jar", "Units"], "rows": [["Orange", "42"], ["Quince", "17"]]],
        ]]
        try await calls("doc_create", ["format": "docx", "spec": spec, "file_name": "sales.docx"], then: "I made the report.")
        try await send("Make me a Word file of the sales", expecting: "I made the report.")
        step("tools: \(toolResults.prefix(600))")
        try await wait("the file is a card under the reply") { cards.contains { $0.name.hasSuffix(".docx") } }
        let card = try XCTUnwrap(cards.first { $0.name.hasSuffix(".docx") })
        XCTAssertEqual(card.name, "sales.docx")
        XCTAssertEqual(card.mime, "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
        XCTAssertNotNil(card.ref, "it can be opened and saved")
        XCTAssertFalse(card.withheld)
        XCTAssertNotNil(chat.state.transcript.items.file("sales.docx"), "the panel lists it too")
        XCTAssertEqual(cards.filter { $0.name == "sales.docx" }.count, 1, "one card: \(cards)")

        // Open (the app's own copy) and Save.
        let opened = await chat.fetch(card)
        let file = try XCTUnwrap(opened, "\(String(describing: chat.state.notice))")
        XCTAssertEqual(file.lastPathComponent, "sales.docx")
        try checkDocx(file, holds: ["Quarterly sales", "Marmalade sold well.", "Quince"])
        let saved = URL(fileURLWithPath: dir + "/saved.docx")
        let done = await chat.save(card, to: saved)
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: saved), try Data(contentsOf: file))
        step("a \(try Data(contentsOf: saved).count) byte docx downloaded (\(documents) document service)")

        // It is still a card when the chat is read again.
        let id = try XCTUnwrap(chat.state.openID)
        chat.open(nil)
        chat.open(id)
        try await wait("the card after reading the chat again") {
            chat.state.openID == id && chat.state.transcript.phase == .ready && cards.contains { $0.name == "sales.docx" && $0.ref != nil }
        }

        // A second call under the same name is a new version of that file.
        var changed = spec
        changed["blocks"] = [["type": "paragraph", "text": "Quince sold better."]]
        try await calls("doc_create", ["format": "docx", "spec": changed, "file_name": "sales.docx"], then: "I made it again.")
        try await send("Make it shorter", expecting: "I made it again.")
        try await wait("two versions in the panel") { chat.state.transcript.items.file("sales.docx")?.versions.count == 2 }
        let second = try XCTUnwrap(cards.first { $0.name == "sales.docx" })
        let again = await chat.fetch(second)
        try checkDocx(try XCTUnwrap(again), holds: ["Quince sold better."])
    }

    func testASpreadsheetAndAHtmlArtifact() async throws {
        try await signIn()
        let sheet: [String: Any] = ["title": "Jars", "sheets": [["name": "Jars", "rows": [["Jar", "Units"], ["Orange", 42]]]]]
        try await calls("doc_create", ["format": "xlsx", "spec": sheet, "file_name": "jars.xlsx"], then: "Here is the sheet.")
        try await send("Make me a spreadsheet", expecting: "Here is the sheet.")
        step("tools: \(toolResults.prefix(600))")
        try await wait("the sheet is a card") { cards.contains { $0.name.hasSuffix(".xlsx") } }
        let card = try XCTUnwrap(cards.first { $0.name.hasSuffix(".xlsx") })
        let fetched = await chat.fetch(card)
        let file = try XCTUnwrap(fetched)
        if documents == "real" {
            let names = try entries(of: file)
            XCTAssertTrue(names.contains("xl/workbook.xml"), "\(names)")
        }

        // A CSV file from the chat's code tool is not made here: the code runs in the web page.
        chat.open(nil)
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": "page", "type": "html", "title": "A page",
                                     "content": "<!doctype html><h1>Jam</h1>"], then: "Here is the page.")
        try await send("Make a page", expecting: "Here is the page.")
        try await wait("an artifact card") { lastBlocks.contains { if case .artifact = $0 { true } else { false } } }
        let artifact = try XCTUnwrap(lastBlocks.compactMap { if case .artifact(let a) = $0 { a } else { nil } }.first)
        XCTAssertEqual(artifact.kind, "html")
        XCTAssertEqual(artifact.title, "A page")
        XCTAssertTrue(artifact.content.contains("<h1>Jam</h1>"))
        XCTAssertTrue(artifact.complete)
        XCTAssertEqual(chat.state.transcript.items.artifact("page")?.versions.count, 1)

        chat.open(nil)
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": "figures", "type": "table", "title": "Figures",
                                     "content": "Jar,Units\nOrange,42\n"], then: "Here are the figures.")
        try await send("Make a table", expecting: "Here are the figures.")
        step("table tool: \(toolResults.prefix(300)) blocks \(lastBlocks)".prefix(500).description)
    }
}

/// b. Artifacts: editing by hand, saving, conflicts, export.
@MainActor
final class ParityRealBTests: ParityRealCase {
    private var made: String { chat.state.transcript.chatID ?? "" }

    private func make(_ identifier: String, _ type: String, _ content: String) async throws {
        chat.open(nil)
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": identifier, "type": type, "title": identifier,
                                     "content": content], then: "Made \(identifier).")
        try await send("Make \(identifier)", expecting: "Made \(identifier).")
        try await wait("\(identifier) can be edited") {
            chat.state.openID == made && chat.state.transcript.items.editable(identifier) != nil
        }
    }

    private func latest(_ identifier: String) -> ArtifactVersion? { chat.state.transcript.items.artifact(identifier)?.latest }

    func testEditingSavingAndAConflict() async throws {
        let context = try await signIn()
        try await make("notes", "markdown", "# Notes\n\nFirst line.\n")
        let chatID = made
        let first = try XCTUnwrap(chat.state.transcript.items.editable("notes"))

        let editor = DocumentEditor(context, conversation: chatID, identifier: "notes", version: first)
        editor.changed = { [unowned self] in chat.reread() }
        // A second window on the same version.
        let other = DocumentEditor(context, conversation: chatID, identifier: "notes", version: first)

        editor.text = "# Notes\n\nEdited by hand.\n"
        XCTAssertTrue(editor.dirty)
        let saved = await editor.save()
        XCTAssertTrue(saved, "\(editor.state)")
        XCTAssertEqual(editor.base, 2)
        try await wait("version 2 is in the chat") { latest("notes")?.number == 2 && latest("notes")?.content == editor.text }
        XCTAssertTrue(lastBlocks.contains { if case .markdown = $0 { true } else { false } })
        XCTAssertTrue(messages.flatMap(\.blocks).contains { if case .edited(let a) = $0 { a.identifier == "notes" && a.version == 2 } else { false } },
                      "the chat says the user edited it: \(messages.flatMap(\.blocks))")

        // Another save from the same session is the same version.
        editor.text += "More.\n"
        let again = await editor.save()
        XCTAssertTrue(again, "\(editor.state)")
        try await wait("the same version holds it") { latest("notes")?.content.contains("More.") == true }
        XCTAssertEqual(latest("notes")?.number, 2)
        _ = await editor.close(saving: true)

        other.text = "# Notes\n\nTyped in the other window.\n"
        let refused = await other.save()
        XCTAssertFalse(refused)
        XCTAssertEqual(other.state, .conflict)
        XCTAssertEqual(other.text, "# Notes\n\nTyped in the other window.\n", "what was typed is kept")
        XCTAssertFalse(latest("notes")?.content.contains("other window") ?? true)
        // "Keep my version": over the newest one.
        try await wait("the newest version is there to keep over") { latest("notes")?.content.contains("More.") == true }
        other.keepMine(on: try XCTUnwrap(latest("notes")))
        XCTAssertEqual(other.state, .editing)
        let kept = await other.save()
        XCTAssertTrue(kept, "\(other.state)")
        chat.reread()
        try await wait("kept mine is version 3") { latest("notes")?.number == 3 && latest("notes")?.content.contains("other window") == true }
        _ = await other.close(saving: true)

        // Export.
        let client = context.client
        let number = try XCTUnwrap(latest("notes")?.number)
        let word = try await client.exportDocument(conversation: chatID, identifier: "notes", version: number, format: "docx")
        let file = URL(fileURLWithPath: dir + "/notes.docx")
        try word.write(to: file)
        try checkDocx(file, holds: ["Typed in the other window."])
        let pdf = try await client.exportDocument(conversation: chatID, identifier: "notes", version: number, format: "pdf")
        XCTAssertEqual(String(decoding: pdf.prefix(5), as: UTF8.self), "%PDF-", "\(pdf.count) bytes")
        step("exported \(word.count) bytes of Word and \(pdf.count) of PDF")

        // "Save as Word file in this chat".
        let name = try await client.makeDocumentFile(conversation: chatID, identifier: "notes", version: number,
                                                     message: try XCTUnwrap(latest("notes")?.messageID))
        XCTAssertTrue(name.hasSuffix(".docx"), name)
        chat.reread()
        try await wait("the Word file is in the chat") { chat.state.transcript.items.file(name) != nil }
        XCTAssertTrue(messages.flatMap(\.blocks).contains {
            if case .files(let files) = $0 { files.contains { $0.name == name && $0.ref != nil } } else { false }
        }, "a card for \(name): \(messages.flatMap(\.blocks))")
    }

    func testTheAssistantTakesTheTurnAndATableExports() async throws {
        let context = try await signIn()
        try await make("figures", "table", "Jar,Units\nOrange,42\n")
        let chatID = made
        let version = try XCTUnwrap(chat.state.transcript.items.editable("figures"))
        let sheet = try await context.client.tableSpreadsheet(content: version.content, title: "Figures")
        XCTAssertEqual(Array(sheet.prefix(2)), [0x50, 0x4b], "\(sheet.count) bytes")
        if documents == "real" {
            let file = URL(fileURLWithPath: dir + "/figures.xlsx")
            try sheet.write(to: file)
            XCTAssertTrue(try entries(of: file).contains("xl/workbook.xml"))
        }

        // Unsaved words while the assistant rewrites the document.
        let editor = DocumentEditor(context, conversation: chatID, identifier: "figures", version: version)
        editor.changed = { [unowned self] in chat.reread() }
        editor.start(every: .milliseconds(200))
        editor.text = "Jar,Units\nOrange,43\n"
        try await ask("scenario", ["key": "default", "scenario": [
            "content": ["Rewritten."], "finishReason": "tool_calls", "initialDelayMs": 1500,
            "toolCalls": [["id": "call-rewrite", "name": "artifact",
                           "arguments": "{\"command\":\"rewrite\",\"identifier\":\"figures\",\"content\":\"Jar,Units\\nQuince,7\\n\"}"]],
        ]])
        XCTAssertTrue(chat.send("Rewrite it"))
        try await wait("the assistant takes the turn: saved and locked", 20) { editor.state == .locked }
        XCTAssertFalse(editor.dirty, "what was typed went first")
        try await wait("the reply ends") { !chat.state.composer.streaming && reply.contains("Rewritten.") }
        try await wait("the editor is given back") { editor.state == .editing }
        try await wait("the assistant's version is in the chat") { latest("figures")?.content.contains("Quince,7") == true }
        editor.follow(try XCTUnwrap(latest("figures")))
        XCTAssertEqual(editor.text, latest("figures")?.content)
        XCTAssertEqual(editor.state, .editing)
        XCTAssertTrue(chat.state.transcript.items.artifact("figures")?.versions.contains { $0.content.contains("Orange,43") } == true,
                      "the words typed are a version of their own: \(String(describing: chat.state.transcript.items.artifact("figures")?.versions))")
        _ = await editor.close(saving: true)
    }
}

/// c. Projects.
@MainActor
final class ParityRealCTests: ParityRealCase {
    func testAProjectFromStartToEnd() async throws {
        let context = try await signIn()
        let list = context.keep("projects") { ProjectsModel(context) }
        await list.load()
        XCTAssertTrue(list.canManage)
        var draft = ProjectDraft(webSearch: true)
        draft.name = "Orchard"
        draft.instructions = "Speak of fruit."
        let made = await list.create(draft)
        let id = try XCTUnwrap(made, "\(String(describing: list.problem))")
        XCTAssertTrue(list.list.items.contains { $0.id == id && $0.name == "Orchard" })
        try await wait("the sidebar has the project") { chat.state.sidebar.projects.contains { $0.id == id } }

        let project = context.project(id, name: "Orchard")
        await project.load()
        XCTAssertEqual(project.phase, .loaded)
        XCTAssertTrue(project.owner && project.canShare && project.canDelete && project.canAddFiles && project.canAddNotes)
        XCTAssertEqual(project.draft.instructions, "Speak of fruit.")
        project.draft.name = "Old orchard"
        project.draft.description = "Trees"
        XCTAssertTrue(project.dirty)
        await project.save()
        XCTAssertNil(project.problem)
        XCTAssertFalse(project.dirty)
        try await wait("renamed in the sidebar") { chat.state.sidebar.projects.contains { $0.id == id && $0.name == "Old orchard" } }

        // A file and a note.
        let files = context.projectFiles(id)
        await files.load()
        let file = URL(fileURLWithPath: dir + "/pears.txt")
        try Data("Pears ripen in September.\n".utf8).write(to: file)
        files.add([file])
        try await wait("the file is in the project", 30) { files.items.contains { $0.name == "pears.txt" } }
        XCTAssertNil(files.problem)
        await files.follow()
        let added = try XCTUnwrap(files.items.first { $0.name == "pears.txt" })
        // This server has no Postgres for passages, so a file cannot be made searchable: the row says why.
        step("project file \(added.status.raw): \(added.error ?? "")")
        XCTAssertNotEqual(added.status.known, .pending)
        XCTAssertTrue(added.status.known == .ready || added.error?.isEmpty == false, "a failed file says why")
        await files.pin(added, true)
        step("pinned: \(String(describing: files.items.first { $0.id == added.id }?.pinned)) \(String(describing: files.problem))")

        let notes = context.projectNotes(id)
        await notes.load()
        XCTAssertTrue(project.hasNotes)
        let noted = await notes.add("Water on Mondays")
        XCTAssertTrue(noted, "\(String(describing: notes.problem))")
        let note = try XCTUnwrap(notes.items.first { $0.text == "Water on Mondays" })
        let changed = await notes.change(note, "Water on Fridays")
        XCTAssertTrue(changed, "\(String(describing: notes.problem))")
        XCTAssertEqual(notes.items.map(\.text), ["Water on Fridays"])
        await notes.delete(try XCTUnwrap(notes.items.first))
        XCTAssertEqual(notes.items, [])

        // A chat moved in, one started inside.
        try await says("Noted.")
        chat.open(nil)
        try await send("A chat about trees", expecting: "Noted.")
        try await wait("the chat has its id") { chat.state.openID?.hasPrefix("new-") == false }
        let moved = try XCTUnwrap(chat.state.openID)
        chat.move(moved, to: id)
        try await wait("the chat is in the project") { chat.state.sidebar.chats.first { $0.id == moved }?.projectID == id }
        for _ in 0..<40 where project.chats.items.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
            await project.chats.load()
        }
        XCTAssertEqual(project.chats.items.map(\.id), [moved])
        let started = await project.newChat()
        let inside = try XCTUnwrap(started, "\(String(describing: project.problem))")
        chat.open(inside)
        try await wait("the new chat is open") { chat.state.openID == inside && chat.state.transcript.phase == .ready }

        // Shared with a user, and taken back.
        let shared = await project.share(kind: "user", "Friend@Example.org")
        XCTAssertTrue(shared, "\(String(describing: project.problem))")
        let member = try XCTUnwrap(project.detail?.members.first, "\(String(describing: project.detail))")
        XCTAssertEqual(member.principal, "friend@example.org")
        await list.load()
        XCTAssertEqual(list.list.items.first { $0.id == id }?.shared, true)
        await project.unshare(member)
        XCTAssertNil(project.problem)
        XCTAssertEqual(project.detail?.members.count, 0)

        await files.remove(added)
        if files.items.contains(where: { $0.id == added.id }) {
            step("a project file can't be removed without the passage store: \(String(describing: files.problem))")
            guard case .server? = files.problem else { return XCTFail("\(String(describing: files.problem))") }
        }

        // Deleted, the chats kept. A project that holds files needs the passage store to be deleted,
        // which this server does not have: then the project stays and the server's words are shown.
        await project.delete(keepChats: true)
        if !project.deleted {
            step("a project with files can't be deleted here: \(String(describing: project.problem))")
            guard case .server? = project.problem else { return XCTFail("\(String(describing: project.problem))") }
        }
        // One without files is deleted, and its chat stays.
        var second = ProjectDraft(webSearch: true)
        second.name = "Meadow"
        let meadow = await list.create(second)
        let other = try XCTUnwrap(meadow, "\(String(describing: list.problem))")
        chat.move(moved, to: other)
        try await wait("the chat is in the second project") { chat.state.sidebar.chats.first { $0.id == moved }?.projectID == other }
        let empty = context.project(other, name: "Meadow")
        await empty.load()
        for _ in 0..<40 where empty.chats.items.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
            await empty.chats.load()
        }
        XCTAssertEqual(empty.chats.items.map(\.id), [moved])
        await empty.delete(keepChats: true)
        XCTAssertTrue(empty.deleted, "\(String(describing: empty.problem))")
        await list.load()
        XCTAssertFalse(list.list.items.contains { $0.id == other })
        try await wait("the chat is out of it") {
            !chat.state.sidebar.projects.contains { $0.id == other }
                && chat.state.sidebar.chats.first { $0.id == moved }.map { $0.projectID == nil } == true
        }
    }
}

/// d. Knowledge bases.
@MainActor
final class ParityRealDTests: ParityRealCase {
    func testAKnowledgeBaseFromStartToEnd() async throws {
        let context = try await signIn()
        XCTAssertTrue(context.has("knowledge"))
        let model = KnowledgePageModel(context)
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        step("knowledge status \(String(describing: model.status)), readers \(model.readers.map(\.id))")
        var draft = KnowledgeBaseDraft()
        draft.name = "Recipes"
        do {
            _ = try await model.create(draft)
        } catch {
            step("a knowledge base can't be made here: \(error)")
            throw error
        }
        let id = try XCTUnwrap(model.openID)
        XCTAssertEqual(model.open?.name, "Recipes")
        model.noteDraft = "Quince jam\nBoil for an hour."
        let noted = await model.addNote()
        let file = URL(fileURLWithPath: dir + "/bread.txt")
        try Data("Knead for ten minutes.\n".utf8).write(to: file)
        await model.fill(id, files: [file], note: "")
        if noted {
            XCTAssertEqual(model.noteDraft, "")
            try await wait("both documents are listed", 30) { model.documents.count == 2 && model.uploads?.items.isEmpty == true }
            await model.follow()
            step("documents \(model.documents.map { "\($0.title): \($0.status) \($0.error ?? "")" })")
            for document in model.documents where document.status == "ready" {
                await model.readText(document.id)
                XCTAssertNotNil(model.text, "\(String(describing: model.problem))")
                model.closeText()
            }
            if let uploaded = model.documents.first(where: { $0.filename == "bread.txt" }), uploaded.hasFile == true {
                let original = await model.file(of: uploaded)
                XCTAssertEqual(try original.map { try String(contentsOf: $0, encoding: .utf8) }, "Knead for ten minutes.\n")
            }
        } else {
            // This server has no Postgres for passages: nothing can be added, and the app says so.
            step("a note can't be added here: \(String(describing: model.problem))")
            guard case .server? = model.problem else { return XCTFail("\(String(describing: model.problem))") }
            XCTAssertEqual(model.noteDraft, "Quince jam\nBoil for an hour.", "what was typed stays")
            try await wait("the file says why it was not added", 30) { model.uploads?.items.first?.failed == true }
            step("the file: \(String(describing: model.uploads?.items.first))")
            model.uploads?.stop()
        }

        // The chat can use it.
        let choices = await chat.knowledgeChoices()
        XCTAssertTrue(choices?.contains { $0.id == id && $0.name == "Recipes" } == true, "\(String(describing: choices))")

        let unknown = await model.share(kind: "user", principal: "nobody@example.org")
        XCTAssertFalse(unknown)
        XCTAssertEqual(model.problem, .server("No such user: nobody@example.org"))
        try await ask("otherUser", ["email": "friend@example.org"])
        let shared = await model.share(kind: "user", principal: "friend@example.org")
        XCTAssertTrue(shared, "\(String(describing: model.problem))")
        XCTAssertEqual(model.shares.map(\.principal), ["friend@example.org"])
        if let share = model.shares.first { await model.stopSharing(share) }
        XCTAssertEqual(model.shares.count, 0)

        if let document = model.documents.first {
            await model.remove(document: document.id)
            XCTAssertNil(model.problem)
            XCTAssertEqual(model.documents.count, 1)
        }
        let deleted = await model.delete()
        if deleted {
            XCTAssertNil(model.openID)
            await model.load()
            XCTAssertFalse(model.bases.contains { $0.id == id })
        } else {
            step("a base can't be deleted without the passage store: \(String(describing: model.problem))")
            guard case .server? = model.problem else { return XCTFail("\(String(describing: model.problem))") }
            XCTAssertEqual(model.openID, id, "it stays on screen")
        }
    }
}

/// e. Memory, skills, instructions, assistants.
@MainActor
final class ParityRealETests: ParityRealCase {
    func testMemoryAndInstructions() async throws {
        let context = try await signIn()
        let memory = MemoryPageModel(context)
        await memory.load()
        XCTAssertEqual(memory.phase, .loaded)
        try await wait("the settings are read") { memory.settings.settings != nil }
        memory.draft = "I grow quinces."
        await memory.add()
        XCTAssertNil(memory.problem)
        XCTAssertEqual(memory.memories.map(\.text), ["I grow quinces."])
        XCTAssertEqual(memory.draft, "")
        memory.edit(try XCTUnwrap(memory.memories.first))
        memory.editDraft = "I grow pears."
        await memory.saveEdit()
        XCTAssertNil(memory.editing)
        XCTAssertEqual(memory.memories.map(\.text), ["I grow pears."])
        memory.settings.change(.memory(false))
        try await wait("memory is off") { memory.settings.settings?.memoryEnabled == false && !memory.settings.saving }
        XCTAssertTrue(memory.settings.failures.isEmpty)
        let readAgain = try await context.client.settings()
        XCTAssertEqual(readAgain.memoryEnabled, false)
        memory.settings.change(.memory(true))
        try await wait("memory is on again") { memory.settings.settings?.memoryEnabled == true && !memory.settings.saving }
        await memory.delete(try XCTUnwrap(memory.memories.first).id)
        XCTAssertEqual(memory.memories, [])

        let kept = try await memory.settings.saveInstructions("Answer in haiku.")
        XCTAssertEqual(kept, "Answer in haiku.")
        let after = try await context.client.settings()
        XCTAssertEqual(after.instructions, "Answer in haiku.")
        _ = try await memory.settings.saveInstructions("")
        let cleared = try await context.client.settings()
        XCTAssertEqual(cleared.instructions ?? "", "")
    }

    func testSkills() async throws {
        let context = try await signIn()
        let skills = SkillsPageModel(context)
        await skills.load()
        XCTAssertEqual(skills.phase, .loaded)
        let content = "---\nname: jam-maker\ndescription: Makes jam.\n---\n\nBoil the fruit.\n"
        _ = try await skills.save(content, id: nil)
        let skill = try XCTUnwrap(skills.own.first { $0.name == "jam-maker" })
        XCTAssertTrue(skill.enabled)
        await skills.show(skill.id)
        XCTAssertTrue(skills.detail?.content?.contains("Boil the fruit.") == true, "\(String(describing: skills.problem))")
        _ = try await skills.save(content.replacingOccurrences(of: "Boil", with: "Simmer"), id: skill.id)
        await skills.show(skill.id)
        XCTAssertTrue(skills.detail?.content?.contains("Simmer the fruit.") == true)
        await skills.setEnabled(skill.id, false)
        XCTAssertNil(skills.problem)
        await skills.load()
        XCTAssertEqual(skills.skills.first { $0.id == skill.id }?.enabled, false)
        await skills.delete(skill.id)
        XCTAssertNil(skills.problem)
        await skills.load()
        XCTAssertFalse(skills.skills.contains { $0.id == skill.id })
    }

    func testAnAssistantUsedInAChat() async throws {
        let context = try await signIn()
        let models = ModelsPageModel(context)
        await models.load()
        XCTAssertEqual(models.phase, .loaded)
        let base = "test-org/test-model"
        XCTAssertNotNil(models.model(base))
        let saved = try await models.save(CustomModelDraft(name: "Jam helper", baseModelID: base, instructions: "Only jam."), id: nil)
        XCTAssertEqual(models.base(of: saved)?.id, base)
        let choice = saved.id
        XCTAssertTrue(choice.hasPrefix("custom:"), "the server's ids are ready to use: \(choice)")
        try await wait("the composer offers it") { chat.state.composer.models.contains { $0.id == choice && $0.name == "Jam helper" } }
        chat.open(nil)
        chat.selectModel(choice)
        XCTAssertEqual(chat.state.composer.modelID, choice)
        try await says("Jam it is.")
        try await send("What shall I make?", expecting: "Jam it is.")
        XCTAssertNil(chat.state.notice)
        XCTAssertEqual(chat.state.composer.modelID, choice, "the chat keeps the assistant")
        let id = try XCTUnwrap(chat.state.openID)
        let conversation = try await context.client.conversation(id)
        XCTAssertEqual(conversation.model, choice)
        let export = await chat.export(includeToolCalls: false)
        XCTAssertTrue(export?.markdown().contains("Jam helper") == true, "the export names it: \(export?.markdown() ?? "")")
        await models.delete(saved.id)
        XCTAssertNil(models.problem)
        XCTAssertFalse(models.assistants.contains { $0.id == saved.id })
        try await wait("the composer no longer offers it") { !chat.state.composer.models.contains { $0.id == choice } }
    }
}

/// f. Connectors, settings, usage, shared links.
@MainActor
final class ParityRealFTests: ParityRealCase {
    func testAConnectorIsAddedChangedAndRemoved() async throws {
        let context = try await signIn()
        // A user's connector must be served over https at a public address, which nothing here can stand in
        // for: the one added answers nowhere, and its tools are never used.
        let address = "https://tools.example.test/mcp"
        let model = ConnectorsPageModel(context)
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        step("connectors at first: \(model.connectors.map(\.name))")
        var draft = ConnectorDraft()
        draft.name = "Echo tools"
        draft.url = address
        draft.kind = .none
        XCTAssertTrue(draft.complete(new: true))
        // An address of numbers is refused in the server's words, and nothing is added.
        var numbers = draft
        numbers.url = "http://127.0.0.1:9/mcp"
        do {
            _ = try await model.add(numbers)
            XCTFail("added over plain http")
        } catch let error as APIError {
            XCTAssertTrue(error.detail.contains("HTTPS"), error.detail)
        }
        XCTAssertEqual(model.own, [])
        _ = try await model.add(draft)
        let added = try XCTUnwrap(model.own.first { $0.name == "Echo tools" }, "\(model.connectors)")
        await model.check(added.id)
        step("after a check: \(String(describing: model.problems[added.id]))".prefix(600).description)
        await model.readDetail(added.id)
        step("detail: \(String(describing: model.details[added.id]))".prefix(600).description)
        try await wait("the composer offers it") { chat.state.composer.connectors.contains { $0.id == added.id } }

        var changed = draft
        changed.name = "Echo tools two"
        _ = try await model.change(added.id, changed, from: draft)
        XCTAssertEqual(model.connector(added.id)?.name, "Echo tools two")
        model.setEnabled(added.id, false)
        try await wait("switched off") { chat.state.composer.connectors.first { $0.id == added.id }.map { !$0.on } ?? true }
        try await wait("the server has it") { model.problems[added.id] == nil }
        model.setEnabled(added.id, true)
        try await wait("switched on in the message box") { chat.state.composer.connectors.first { $0.id == added.id }?.on == true }

        let deleted = await model.delete(added.id)
        XCTAssertTrue(deleted, "\(String(describing: model.problems[added.id]))")
        XCTAssertNil(model.connector(added.id))
        try await wait("gone from the message box") { !chat.state.composer.connectors.contains { $0.id == added.id } }
    }

    func testSettingsAndUsage() async throws {
        let context = try await signIn()
        let settings = context.userSettings
        await settings.load()
        XCTAssertEqual(settings.phase, .loaded)
        settings.change(.language("it"))
        settings.change(.webSearch(false))
        settings.change(.toolApproval(.manual))
        settings.change(.notification(.chatTurn, false))
        try await wait("saved") { !settings.saving }
        XCTAssertEqual(settings.failures.map(\.key), [])
        let read = try await context.client.settings()
        XCTAssertEqual(read.language, "it")
        XCTAssertEqual(read.webSearchEnabled, false)
        settings.change(.language(nil))
        settings.change(.webSearch(true))
        settings.change(.notification(.chatTurn, true))
        try await wait("set back") { !settings.saving }
        XCTAssertEqual(settings.failures.map(\.key), [])

        let usage = UsagePageModel(context)
        await usage.load()
        XCTAssertEqual(usage.phase, .loaded)
        step("usage: \(usage.sections)".prefix(500).description)
        let footer = UsageModel(context)
        XCTAssertTrue(footer.offered)
        await footer.load()
        step("summary: \(String(describing: footer.summary))".prefix(300).description)
    }

    func testSharedLinksAreListedAndTakenBack() async throws {
        let context = try await signIn()
        XCTAssertTrue(context.has("artifactSharing"))
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": "leaflet", "type": "markdown", "title": "Leaflet",
                                     "content": "# Jam\n"], then: "Here it is.")
        try await send("Make a leaflet", expecting: "Here it is.")
        let id = try XCTUnwrap(chat.state.openID)
        // The app has no way to make a link; it is made here as the web page makes it.
        struct Made: Decodable { var url: String }
        let made: Made = try await context.client.decode(CereaClient.Call(method: "POST", path: ["shares"], body: try CereaClient.json([
            "kind": .string("artifact"), "conversationId": .string(id), "identifier": .string("leaflet"), "version": .int(1),
            "audience": .string("anyone"), "expiryDays": .int(30),
        ])))
        XCTAssertFalse(made.url.isEmpty)
        let links = SharedLinksPageModel(context)
        await links.load()
        XCTAssertEqual(links.phase, .loaded)
        XCTAssertTrue(links.enabled)
        let link = try XCTUnwrap(links.links.first { $0.title == "Leaflet" }, "\(links.links)")
        XCTAssertEqual(link.audience, "anyone")
        XCTAssertEqual(link.status, "active")
        XCTAssertNotNil(link.expiresAt)
        XCTAssertEqual(link.conversationId, id)
        await links.revoke(link.id)
        XCTAssertNil(links.problem)
        XCTAssertEqual(links.links.first { $0.id == link.id }?.status, "revoked")
        await links.load()
        XCTAssertEqual(links.links.first { $0.id == link.id }.map(\.status) ?? "revoked", "revoked")
    }
}

/// f2. Public links made, changed and revoked from the app's own dialog model, and opened as a visitor would.
@MainActor
final class ParityRealShareTests: ParityRealCase {
    private func visit(_ address: URL?) async throws -> Int {
        let url = try XCTUnwrap(address)
        let configuration = URLSessionConfiguration.ephemeral
        let (_, response) = try await URLSession(configuration: configuration).data(from: url)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    func testAPublicLinkToAnArtifactAndToAFile() async throws {
        let context = try await signIn()
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": "poster", "type": "markdown", "title": "Poster",
                                     "content": "# Jam\n"], then: "Here it is.")
        try await send("Make a poster", expecting: "Here it is.")
        let id = try XCTUnwrap(chat.state.openID)
        let target = ShareTarget(.artifact(conversation: id, identifier: "poster", version: 1, latest: 1), title: "Poster")
        let model = ShareLinkModel(context, target: target)
        await model.load()
        XCTAssertNil(model.existing)
        await model.setAudience("anyone")
        await model.create()
        XCTAssertNil(model.problem)
        let first = try XCTUnwrap(model.address)
        step("link \(first)")
        var status = try await visit(first)
        XCTAssertEqual(status, 200)

        // Another dialog finds it and manages it.
        let later = ShareLinkModel(context, target: ShareTarget(
            .artifact(conversation: id, identifier: "poster", version: 1, latest: 2), title: "Poster"))
        await later.load()
        XCTAssertEqual(later.existing?.id, model.existing?.id)
        XCTAssertTrue(later.behind)
        await later.setExpiry(nil)
        XCTAssertNil(later.problem)
        XCTAssertNil(later.existing?.expiresAt)
        await later.setExpiry(7)
        XCTAssertNotNil(later.existing?.expiresAt)
        XCTAssertEqual(later.shownExpiry(), 7)
        await later.replace()
        XCTAssertNil(later.problem)
        XCTAssertNotEqual(later.address, first)
        status = try await visit(first)
        XCTAssertEqual(status, 404)
        status = try await visit(later.address)
        XCTAssertEqual(status, 200)
        await later.setAudience("signed_in")
        XCTAssertNil(later.problem)
        XCTAssertEqual(later.existing?.audience, "signed_in")

        try await calls("artifact", ["command": "rewrite", "identifier": "poster", "content": "# Jam, again\n"],
                        then: "Changed.")
        try await send("Change it", expecting: "Changed.")
        await later.updateToLatest()
        XCTAssertNil(later.problem)
        XCTAssertEqual(later.existing?.version, 2)
        await later.revoke()
        XCTAssertNil(later.problem)
        XCTAssertNil(later.existing)

        chat.open(nil)
        chat.selectModel("test-org/artifact-tool")
        let sheet: [String: Any] = ["title": "Jars", "sheets": [["name": "Jars", "rows": [["Jar", "Units"], ["Orange", 42]]]]]
        try await calls("doc_create", ["format": "xlsx", "spec": sheet, "file_name": "jars.xlsx"], then: "Here is the sheet.")
        try await send("Make me a spreadsheet", expecting: "Here is the sheet.")
        let fileChat = try XCTUnwrap(chat.state.openID)
        let made = try XCTUnwrap(chat.state.transcript.items.file("jars.xlsx"))
        let fileID = try XCTUnwrap(made.latest.fileID), versionID = try XCTUnwrap(made.latest.versionID)
        let file = ShareLinkModel(context, target: ShareTarget(
            .file(conversation: fileChat, name: made.name, fileID: fileID, versionID: versionID), title: "jars.xlsx"))
        await file.load()
        await file.create()
        XCTAssertNil(file.problem)
        XCTAssertNotNil(file.address)
        let again = ShareLinkModel(context, target: file.target)
        await again.load()
        XCTAssertEqual(again.existing?.id, file.existing?.id)
        await again.revoke()
        XCTAssertNil(again.problem)
    }
}

/// g. The list of chats, export, versions, editing a message.
@MainActor
final class ParityRealGTests: ParityRealCase {
    private func newChat(_ question: String, _ answer: String) async throws -> String {
        try await says(answer)
        chat.open(nil)
        try await send(question, expecting: answer)
        try await wait("the chat is listed as \(question)") {
            chat.state.openID?.hasPrefix("new-") == false
                && chat.state.sidebar.chats.contains { $0.id == chat.state.openID && $0.title == question }
        }
        return try XCTUnwrap(chat.state.openID)
    }

    func testSearchArchiveAndSeveral() async throws {
        let context = try await signIn()
        let one = try await newChat("About marmalade", "Oranges and sugar.")
        let two = try await newChat("About bread", "Flour and water.")
        let three = try await newChat("About cheese", "Milk and rennet.")

        let list = ChatsModel(context)
        await list.open()
        XCTAssertEqual(list.phase, .loaded)
        XCTAssertTrue(Set([one, two, three]).isSubset(of: Set(list.rows.map(\.id))))
        list.input = "rennet"
        await list.submit()
        XCTAssertEqual(list.rows.map(\.id), [three], "found by what a message says")
        XCTAssertNotNil(list.rows.first?.snippet)
        chat.search("flour")
        try await wait("the sidebar finds it too") { chat.state.sidebar.results?.map(\.id) == [two] }
        chat.search("")
        list.input = ""
        await list.submit()

        await list.act(.archive, on: [one, two])
        XCTAssertFalse(list.rows.contains { $0.id == one || $0.id == two })
        XCTAssertFalse(chat.state.sidebar.chats.contains { $0.id == one || $0.id == two })
        await list.show(.archived)
        // Another test of the same server may have left an archived chat of its own.
        XCTAssertTrue(Set([one, two]).isSubset(of: Set(list.rows.map(\.id))))
        await list.act(.unarchive, on: [one])
        XCTAssertTrue(list.rows.contains { $0.id == two })
        XCTAssertFalse(list.rows.contains { $0.id == one })
        await list.show(.chats)
        XCTAssertTrue(list.rows.contains { $0.id == one })
        try await wait("back in the sidebar") { chat.state.sidebar.chats.contains { $0.id == one } }
        await list.act(.delete, on: [one, three])
        XCTAssertFalse(list.rows.contains { $0.id == one || $0.id == three })
        XCTAssertNil(chat.state.notice)
    }

    func testVersionsEditingAndExport() async throws {
        try await signIn()
        let id = try await newChat("Which jar?", "The small one.")
        func lastID(_ role: LiveMessage.Role) -> String { messages.last { $0.role == role }?.id ?? "" }

        try await says("The tall one.")
        chat.retry(lastID(.assistant))
        try await wait("tried again") { !chat.state.composer.streaming && reply == "The tall one." }
        XCTAssertEqual(messages.last?.branchCount, 2)
        chat.showBranch(lastID(.assistant), -1)
        try await wait("the version before") { reply == "The small one." }
        XCTAssertEqual(messages.last?.branch?.index, 1)
        chat.showBranch(lastID(.assistant), 1)
        try await wait("and the newer again") { reply == "The tall one." }

        try await says("The blue one.")
        XCTAssertTrue(chat.edit(lastID(.user), "Which colour?"))
        try await wait("answered the edit") { !chat.state.composer.streaming && reply == "The blue one." }
        XCTAssertEqual(text(messages.last { $0.role == .user }), "Which colour?")
        XCTAssertEqual(messages.last { $0.role == .user }?.branchCount, 2)
        chat.showBranch(lastID(.user), -1)
        try await wait("the question before") { text(messages.last { $0.role == .user }) == "Which jar?" }

        let found = await chat.export(includeToolCalls: true)
        let export = try XCTUnwrap(found)
        XCTAssertEqual(export.id, id)
        XCTAssertEqual(export.title, "Which jar?")
        let markdown = export.markdown()
        XCTAssertTrue(markdown.contains("Which jar?") && markdown.contains("The tall one."), markdown)
        XCTAssertFalse(markdown.contains("Which colour?"), "only the branch on screen")
        let json = String(decoding: try export.data(.json), as: UTF8.self)
        XCTAssertTrue(json.contains("Which jar?"), json)
    }
}

/// h. Schedules and tools.
@MainActor
final class ParityRealHTests: ParityRealCase {
    func testAScheduleFromStartToEnd() async throws {
        let context = try await signIn()
        let model = SchedulesModel(context)
        await model.load()
        XCTAssertEqual(model.phase, .loaded, "\(model.phase)")
        XCTAssertTrue(model.chatsOffered)
        step("access \(String(describing: model.access))")
        model.new(ScheduleDraft(kind: .chat))
        let editor = try XCTUnwrap(model.editor)
        await editor.load()
        XCTAssertFalse(editor.chatModels.isEmpty)
        editor.draft.name = "Morning jam"
        editor.draft.prompt = "What shall I cook?"
        editor.draft.chatMode = .new
        editor.draft.model = "test-org/test-model"
        editor.draft.repeats = .daily
        editor.draft.at = "07:30"
        await editor.refreshPreview()
        XCTAssertNil(editor.previewProblem)
        XCTAssertFalse(editor.preview == nil, "the next times are shown")
        let saved = await editor.save()
        XCTAssertTrue(saved, "\(String(describing: editor.problem)) \(String(describing: editor.failure))")
        let made = try XCTUnwrap(model.schedules.first { $0.name == "Morning jam" })
        XCTAssertTrue(made.enabled)
        XCTAssertNotNil(made.nextRunAt)

        model.edit(made)
        let second = try XCTUnwrap(model.editor)
        await second.load()
        XCTAssertEqual(second.draft.at, "07:30")
        XCTAssertFalse(second.unsaved)
        second.draft.name = "Evening jam"
        second.draft.at = "19:00"
        let changed = await second.save()
        XCTAssertTrue(changed, "\(String(describing: second.problem)) \(String(describing: second.failure))")
        XCTAssertEqual(model.schedule(made.id)?.name, "Evening jam")

        await model.setEnabled(made.id, false)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.schedule(made.id)?.enabled, false)
        await model.setEnabled(made.id, true)
        XCTAssertEqual(model.schedule(made.id)?.enabled, true)

        try await says("Make quince jam.", title: "Evening jam")
        await model.runNow(made.id)
        XCTAssertNil(model.problem)
        XCTAssertNotNil(model.ran)
        model.showHistory(made.id)
        let history = try XCTUnwrap(model.history)
        var run: ScheduleOccurrence?
        for _ in 0..<150 where run?.result?.chat == nil || run?.status.raw == "running" {
            try await Task.sleep(nanoseconds: 200_000_000)
            await history.load()
            run = history.items.first
        }
        step("run: \(String(describing: run))".prefix(600).description)
        let conversation = try XCTUnwrap(run?.result?.chat?.conversationId, "\(history.items)")
        chat.reload()
        try await wait("the run's chat is marked unread") { chat.state.sidebar.chats.first { $0.id == conversation }?.unread == true }
        chat.open(conversation)
        try await wait("read once it is opened") { chat.state.sidebar.chats.first { $0.id == conversation }?.unread == false }
        try await wait("the run's chat holds the reply") { chat.state.openID == conversation && reply == "Make quince jam." }

        await model.delete(made.id)
        XCTAssertNil(model.problem)
        XCTAssertNil(model.schedule(made.id))
        await model.load()
        XCTAssertNil(model.schedule(made.id))
    }

    func testToolsWithTheStandInModels() async throws {
        let context = try await signIn()
        let status = ToolStatusModel(context)
        await status.load()
        XCTAssertEqual(status.phase, .loaded)
        let tools = try XCTUnwrap(status.status)
        step("tools: \(tools)".prefix(900).description)

        let pdf = URL(fileURLWithPath: dir + "/scan.pdf")
        try Data("%PDF-1.4\n% a stand-in\n".utf8).write(to: pdf)
        let extraction = ToolRunModel(context, tool: .extraction)
        extraction.choose(pdf, maxBytes: tools.extraction.maxBytes)
        XCTAssertNil(extraction.problem)
        extraction.run()
        await extraction.finished()
        step("extraction: \(String(describing: extraction.result?.text)) \(String(describing: extraction.problem))".prefix(300).description)
        XCTAssertTrue(extraction.result?.text.contains("Page one of the mock PDF") == true, "\(String(describing: extraction.problem))")
        await extraction.history.load()
        XCTAssertEqual(extraction.history.items.count, 1)
        await extraction.delete(try XCTUnwrap(extraction.history.items.first))
        XCTAssertEqual(extraction.history.items.count, 0)

        let wave = URL(fileURLWithPath: dir + "/a.wav")
        try Self.wave.write(to: wave)
        let transcription = ToolRunModel(context, tool: .transcription)
        transcription.choose(wave, maxBytes: tools.transcription.maxBytes)
        transcription.run()
        await transcription.finished()
        XCTAssertEqual(transcription.result?.text, "The launch is on Tuesday, said the mock voice.",
                       "\(String(describing: transcription.problem))")
        let dictated = await chat.transcribe(wave, type: "audio/wav")
        XCTAssertEqual(dictated, "The launch is on Tuesday, said the mock voice.", "\(String(describing: chat.state.notice))")

        let speech = SpeechModel(context)
        let offered = tools.speech
        if offered.available {
            await speech.start(offered)
            XCTAssertFalse(speech.voices.isEmpty)
            speech.text = "Jam."
            speech.run(maxCharacters: offered.maxChars)
            await speech.finished()
            XCTAssertNil(speech.problem)
            XCTAssertEqual(speech.audio.map { String(decoding: $0.data.prefix(4), as: UTF8.self) }, "RIFF")
        } else {
            step("speech is not offered: \(String(describing: tools.speech))")
        }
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
}

/// j. Cerea served under `/chat`, and an address typed without it.
@MainActor
final class ParityRealJTests: ParityRealCase {
    func testTheBareAddressFindsCereaUnderChat() async throws {
        guard let origin = ProcessInfo.processInfo.environment["CEREA_API_CHAT"] else {
            throw XCTSkip("the checkout has no build made with APP_BASE=/chat in build-chat/")
        }
        try await pace()
        launch()
        chat.submitServer(origin)
        try await wait("signed in", 60) {
            chat.state.phase == .signedIn && chat.state.sidebar.phase == .loaded && !chat.state.composer.models.isEmpty
        }
        XCTAssertNil(chat.state.notice)
        let context = try XCTUnwrap(chat.pages)
        XCTAssertEqual(context.client.session.server.path, "/chat", "\(context.client.session.server)")
        try await says("Found it.")
        try await send("Are you there?", expecting: "Found it.")
    }
}

/// A Cerea 0.97.0: the pages whose calls came after it are not offered. Only with `CEREA_API_REVISION=1`.
@MainActor
final class ParityRealOldTests: ParityRealCase {
    func testWhatCameLaterIsHidden() async throws {
        try XCTSkipUnless(Self.serverRevision == 1, "for a 0.97.0 checkout")
        let context = try await signIn()
        XCTAssertEqual(context.revision, 1)
        XCTAssertFalse(UsageModel(context).offered)
        XCTAssertFalse(ProjectsModel(context).canManage)
        XCTAssertFalse(ConnectorsPageModel(context).computersOffered)
        XCTAssertFalse(chat.state.composer.choices.knowledgeOffered)
        let projects = ProjectsModel(context)
        await projects.load()
        XCTAssertEqual(projects.list.phase, .loaded)
        let chats = ChatsModel(context)
        await chats.open()
        XCTAssertEqual(chats.phase, .loaded)
    }
}

/// i. A computer that runs coding agents: sessions, files, git, a terminal. Only with `--agent`.
@MainActor
final class ParityRealITests: ParityRealCase {
    private var agents: AgentsEngine!
    private var computer = ""
    private var workspace = ""
    private var folder = ""

    private func connect() async throws -> PageContext {
        let environment = ProcessInfo.processInfo.environment
        guard let computer = environment["CEREA_AGENT_COMPUTER"], !computer.isEmpty,
              let workspace = environment["CEREA_AGENT_WORKSPACE"], let folder = environment["CEREA_AGENT_FOLDER"] else {
            throw XCTSkip("run through scripts/real-server/run.mjs --parity --agent")
        }
        (self.computer, self.workspace, self.folder) = (computer, workspace, folder)
        try await pace()
        launch()
        agents = AgentsEngine(environment: AgentsEnvironment(notify: { _ in }))
        chat.agents = agents
        chat.start()
        chat.submitServer(server)
        try await wait("signed in", 60) { chat.state.phase == .signedIn }
        try await wait("the computer is online with its folder", 60) {
            agents.state.phase == .ready && agents.state.computers.contains {
                $0.id == computer && $0.status == .online && $0.folders.contains { $0.id == workspace }
            }
        }
        let context = try XCTUnwrap(chat.pages)
        try await wait("what the server offers is known") { context.revision >= 2 }
        return context
    }

    private func agentSays(_ scenario: [String: Any]) async throws {
        try await ask("agentScenario", ["scenario": scenario])
    }

    private var open: AgentSession? { agents.state.open }
    private var agentReply: String {
        (open?.messages ?? []).filter { $0.role == .assistant }.flatMap(\.blocks)
            .compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }
    private var openAsk: LiveAsk? {
        (open?.messages ?? []).flatMap(\.blocks).lazy
            .compactMap { if case .ask(let ask) = $0, ask.status == .open { ask } else { nil } }.first
    }

    private func read(_ name: String) throws -> String { try String(contentsOfFile: folder + "/" + name, encoding: .utf8) }

    func testSessionChangesUndoPermissionsAndSlashCommands() async throws {
        _ = try await connect()
        try await agentSays(["content": ["Looked ", "around."]])
        agents.beginStart(computer: computer, folder: workspace)
        try await wait("the sheet has its choices", 60) {
            agents.state.start.map { !$0.loading && !$0.models.isEmpty } ?? false
        }
        agents.updateStart { $0.mode = "build" }
        agents.start("Look around")
        try await wait("first reply", 90) { open?.phase == .ready && open?.turn == .idle && agentReply.contains("around.") }
        let ref = try XCTUnwrap(open?.ref)
        step("abilities \(String(describing: open?.abilities))".prefix(600).description)

        // Permissions: allow everything, so that an edit runs without asking.
        XCTAssertEqual(open?.permissions, .ask)
        agents.setPermissions(.allow, of: ref)
        try await wait("permissions taken", 60) { open?.permissions == .allow }
        XCTAssertNil(agents.state.notice)
        let before = try read("README.md")
        let arguments = #"{"path":"\#(folder)/README.md","oldString":"Demo project","newString":"Parity project"}"#
        try await agentSays(["toolCalls": [["id": "call_edit", "name": "edit", "arguments": arguments]],
                             "finishReason": "tool_calls", "content": ["Renamed ", "it."]])
        XCTAssertTrue(agents.send("Rename the project", to: ref))
        try await wait("edited without an ask", 90) { open?.turn == .idle && agentReply.contains("it.") }
        XCTAssertNil(openAsk)
        XCTAssertTrue(try read("README.md").contains("Parity project"))
        agents.showChanges(.session)
        try await wait("the session's changes list the file", 60) {
            agents.state.changes?.phase == .ready && agents.state.changes?.files.contains { $0.path == "README.md" } == true
        }
        agents.showChanges(nil)

        // Undo back to before that message, and take the undo back.
        XCTAssertEqual(open?.abilities.undo, true, "\(String(describing: open?.abilities))")
        let asked = try XCTUnwrap(open?.messages.last { $0.role == .user }?.id)
        agents.undo(asked, of: ref)
        try await wait("undone", 90) { open?.undone == true }
        XCTAssertNil(agents.state.notice)
        if open?.abilities.restoresFiles == true {
            try await wait("the file is as it was", 30) { (try? read("README.md")) == before }
        } else {
            step("this engine does not put files back")
        }
        if open?.abilities.redo == true {
            agents.undo(nil, of: ref)
            try await wait("redone", 90) { open?.undone == false && (try? read("README.md"))?.contains("Parity project") == true }
        }
        agents.setPermissions(.plan, of: ref)
        try await wait("plan", 60) { open?.permissions == .plan }
        agents.setPermissions(.ask, of: ref)
        try await wait("ask", 60) { open?.permissions == .ask }

        // Slash commands.
        agents.loadCommands(ref)
        try await wait("the commands are listed", 30) { open?.commands?.contains { $0.name == "review" } == true }
        step("commands: \(open?.commands?.map(\.name) ?? [])")
        try await agentSays(["content": ["Hello ", "Ada."]])
        XCTAssertTrue(agents.send("/review Ada", to: ref))
        try await wait("asked to confirm, or run", 60) { open?.commandToConfirm != nil || agentReply.contains("Ada.") }
        if let confirm = open?.commandToConfirm {
            step("confirm: \(confirm)".prefix(400).description)
            agents.confirmCommand(confirm.id, of: ref)
        }
        try await wait("the command ran", 90) { open?.turn == .idle && agentReply.contains("Ada.") }
        XCTAssertNil(agents.state.notice)
        agents.delete(ref)
        try await wait("deleted", 60) { open == nil }
        // What the tests after this read.
        let data = try before.data(using: .utf8).map { $0 } ?? Data()
        try data.write(to: URL(fileURLWithPath: folder + "/README.md"))
    }

    func testFilesGitAndATerminal() async throws {
        let context = try await connect()
        let files = CodeFilesModel(context, computer: computer, folder: workspace)
        await files.refresh()
        XCTAssertNil(files.failed[""])
        XCTAssertTrue(Set(files.rows.map(\.entry.name)).isSuperset(of: ["README.md", "greet.py"]), "\(files.rows.map(\.entry.name))")
        await files.open("greet.py")
        XCTAssertEqual(files.currentFile?.kind, .text, "\(String(describing: files.currentFile))")
        XCTAssertEqual(files.currentFile?.editable, true)
        let text = try XCTUnwrap(files.currentFile?.text)
        XCTAssertEqual(text, try read("greet.py"))
        files.type("greet.py", text + "# saved from the app\n")
        XCTAssertTrue(files.unsaved)
        await files.save("greet.py")
        XCTAssertNil(files.currentFile?.problem)
        XCTAssertFalse(files.unsaved)
        XCTAssertEqual(try read("greet.py"), text + "# saved from the app\n")

        // Changed on the computer meanwhile: nothing is written over it unasked.
        files.type("greet.py", text + "# mine\n")
        try (text + "# theirs\n").write(toFile: folder + "/greet.py", atomically: true, encoding: .utf8)
        await files.save("greet.py")
        XCTAssertEqual(files.currentFile?.conflicted, true, "\(String(describing: files.currentFile))")
        XCTAssertEqual(files.currentFile?.theirs, text + "# theirs\n")
        XCTAssertEqual(files.currentFile?.draft, text + "# mine\n")
        XCTAssertEqual(try read("greet.py"), text + "# theirs\n")
        await files.save("greet.py", overwrite: true)
        XCTAssertEqual(files.currentFile?.conflicted, false)
        XCTAssertEqual(try read("greet.py"), text + "# mine\n")

        let git = GitModel(context, computer: computer, folder: workspace)
        await git.load()
        XCTAssertEqual(git.phase, .ready)
        let change = try XCTUnwrap(git.unstaged.first { $0.path == "greet.py" }, "\(String(describing: git.state))")
        await git.diff("greet.py", staged: false)
        XCTAssertTrue(git.hunks[GitModel.diffKey("greet.py", staged: false)]?.flatMap(\.lines)
            .contains { $0.text.contains("# mine") } == true, "\(String(describing: git.diffs))")
        await git.stage([change], staged: true)
        XCTAssertNil(git.problem)
        XCTAssertEqual(git.staged.map(\.path), ["greet.py"])
        await git.stage(git.staged, staged: false)
        XCTAssertEqual(git.staged.map(\.path), [])
        await git.stage(git.unstaged.filter { $0.path == "greet.py" }, staged: true)
        git.message = "Say mine"
        XCTAssertTrue(git.canCommit)
        await git.commit()
        XCTAssertNil(git.problem, "\(String(describing: git.problem))")
        XCTAssertNotNil(git.committed)
        XCTAssertEqual(git.message, "")
        XCTAssertFalse(git.unstaged.contains { $0.path == "greet.py" })

        #if os(Linux)
        // The system's WebSocket needs a newer libcurl than Linux here has: a plain one stands in.
        let terminals = TerminalsModel(context, computer: computer, folder: workspace, dialer: PlainDialer())
        #else
        let terminals = TerminalsModel(context, computer: computer, folder: workspace)
        #endif
        await terminals.load()
        XCTAssertEqual(terminals.phase, .ready, "\(terminals.phase)")
        await terminals.open(columns: 90, rows: 25)
        XCTAssertNil(terminals.problem)
        let id = try XCTUnwrap(terminals.current)
        let connection = terminals.connection(id)
        connection.connect()
        for _ in 0..<200 where connection.state != .live { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(connection.state, .live)
        func shown() -> String {
            connection.screen.text(from: (0, 0), to: (connection.screen.lineCount - 1, 999))
        }
        connection.type(Array("echo par$((40+2))\r".utf8))
        try await wait("what was typed ran", 60) { shown().contains("par42") }
        connection.resize(columns: 77, rows: 20)
        connection.type(Array("stty size\r".utf8))
        try await wait("the shell knows the new size", 60) { shown().contains("20 77") }
        await terminals.end(id)
        XCTAssertNil(terminals.problem)
        XCTAssertFalse(terminals.terminals.contains { $0.id == id })
        // As on the web, the computer keeps an ended shell listed for a while: ending it again takes it off.
        await terminals.load()
        if terminals.terminals.contains(where: { $0.id == id }) {
            step("still listed after ending, as ended")
            await terminals.end(id)
            await terminals.load()
        }
        XCTAssertFalse(terminals.terminals.contains { $0.id == id }, "\(terminals.terminals)")
    }
}

#if os(Linux)
import Glibc

/// A WebSocket over plain TCP, enough for a terminal of a server on this machine.
private struct PlainDialer: TerminalDialer {
    func open(_ url: URL) async -> any TerminalSocket { PlainSocket(url: url) }
}

private final class PlainSocket: TerminalSocket, @unchecked Sendable {
    private let handle: Int32
    private let lock = NSLock()
    private var buffer = Data()
    private var upgraded = false

    init(url: URL) {
        handle = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(url.port ?? 80).bigEndian
        inet_pton(AF_INET, url.host ?? "127.0.0.1", &address.sin_addr)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return }
        let target = url.path + (url.query.map { "?" + $0 } ?? "")
        write(Data(("GET \(target) HTTP/1.1\r\nHost: \(url.host ?? ""):\(url.port ?? 80)\r\nUpgrade: websocket\r\n"
            + "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: cGFyaXR5cGFyaXR5cGFyaQ==\r\n\r\n").utf8))
    }

    private func write(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = Glibc.send(handle, bytes.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL))
                if n <= 0 { return }
                sent += n
            }
        }
    }

    private func frame(_ kind: UInt8, _ payload: Data) {
        var out = Data([0x80 | kind])
        if payload.count < 126 {
            out.append(0x80 | UInt8(payload.count))
        } else {
            out.append(0x80 | 126)
            out.append(UInt8(payload.count >> 8 & 0xff)); out.append(UInt8(payload.count & 0xff))
        }
        out.append(Data(count: 4)) // a mask of zeros leaves the bytes as they are
        out.append(payload)
        write(out)
    }

    private func fill() throws {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = recv(handle, &chunk, chunk.count, 0)
        guard n > 0 else { throw URLError(.networkConnectionLost) }
        buffer.append(contentsOf: chunk[0..<n])
    }

    private func take(_ count: Int) throws -> Data {
        while buffer.count < count { try fill() }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }

    private func read() throws -> TerminalMessage {
        if !upgraded {
            var head = Data()
            while !head.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) { head.append(try take(1)) }
            guard String(decoding: head, as: UTF8.self).contains(" 101 ") else { throw URLError(.badServerResponse) }
            upgraded = true
        }
        var message = Data()
        var kind: UInt8 = 0
        while true {
            let start = [UInt8](try take(2))
            var length = Int(start[1] & 0x7f)
            if length == 126 { length = try take(2).reduce(0) { $0 << 8 | Int($1) } }
            else if length == 127 { length = try take(8).reduce(0) { $0 << 8 | Int($1) } }
            let payload = try take(length)
            let code = start[0] & 0x0f
            if code == 8 { throw URLError(.networkConnectionLost) }
            if code == 9 { frame(10, payload); continue }
            if code == 10 { continue }
            if code != 0 { kind = code }
            message.append(payload)
            if start[0] & 0x80 != 0 { break }
        }
        return kind == 1 ? .text(String(decoding: message, as: UTF8.self)) : .bytes(message)
    }

    func send(_ message: TerminalMessage) async throws {
        switch message {
        case .bytes(let data): frame(2, data)
        case .text(let text): frame(1, Data(text.utf8))
        }
    }

    func receive() async throws -> TerminalMessage {
        try await withCheckedThrowingContinuation { done in
            Thread.detachNewThread { done.resume(with: Result { try self.read() }) }
        }
    }

    func close() {
        shutdown(handle, Int32(SHUT_RDWR))
    }

    deinit { Glibc.close(handle) }
}
#endif
#endif

final class ParityRealDocumentPictureTests: ParityRealCase {
    func testAPictureIsKeptForAChatsDocuments() async throws {
        let context = try await signIn()
        chat.selectModel("test-org/artifact-tool")
        try await calls("artifact", ["command": "create", "identifier": "notes", "type": "markdown", "title": "Notes",
                                     "content": "# Notes\n"], then: "Here it is.")
        try await send("Write notes", expecting: "Here it is.")
        let id = try XCTUnwrap(chat.state.openID)
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAX+XAvgAAAABJRU5ErkJggg=="))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let upload = try await context.client.upload(file: file, name: "dot.png", type: "image/png")
        let picture = try await context.client.addDocumentPicture(conversation: id, uploadID: upload.id)
        XCTAssertTrue(picture.ref.hasPrefix("cerea-file:"), picture.ref)
        let parts = DocumentPart.split("![dot](\(picture.ref))")
        guard case .picture(_, let hash)? = parts.first else { return XCTFail("not read as a picture: \(picture.ref)") }
        let back = try await context.client.documentPicture(conversation: id, sha256: hash)
        XCTAssertEqual(RasterPicture.type(of: back), "image/png")
    }
}
