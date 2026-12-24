#if DEBUG
import AppKit
import CereaCore
import SwiftUI
import WebKit

/// Debug builds only, for runs against a test server:
/// `--server <address>` connects to it, `--browser <program>` gets the sign-in address in place of
/// the browser, `--data <folder>` keeps everything there, and `--e2e <folder> --control <address>`
/// walks through the app, pictures its window and quits, still signed in; `--again` is the second
/// run, which starts from what the first one left; `--keys on|off` is a relaunch that checks where the
/// keyboard goes, with macOS keyboard navigation as said; `--certificate` walks through a self-signed server.
@MainActor
enum EndToEnd {
    nonisolated static func value(_ name: String) -> String? {
        let arguments = CommandLine.arguments
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    static func driver(store: MacStore) -> LiveDriver {
        var preferences: DefaultsPreferences?
        let again = CommandLine.arguments.contains("--again") || value("--keys") != nil
        if value("--data") != nil, let defaults = UserDefaults(suiteName: "org.cerea.e2e") {
            if !again { defaults.removePersistentDomain(forName: "org.cerea.e2e") }
            // The window's choices too: never the real app's.
            AppDefaults.current = defaults
            preferences = DefaultsPreferences(defaults)
        }
        let system = LiveSystem(dataDirectory: value("--data"), browser: value("--browser"), preferences: preferences)
        let driver = LiveDriver(store: store, system: system)
        if let folder = value("--e2e"), let server = value("--server") {
            Task { @MainActor in
                let walk = Walk(store: store, folder: URL(fileURLWithPath: folder, isDirectory: true),
                                control: value("--control") ?? "")
                do {
                    if CommandLine.arguments.contains("--certificate") {
                        try await walk.certificate(server: server)
                        print("e2e: certificate run done")
                    } else if let keys = value("--keys") {
                        try await walk.keys(navigation: keys == "on")
                        AppDefaults.current.synchronize()
                        print("e2e: keys \(keys) done")
                    } else if again {
                        try await walk.again(server: server)
                        print("e2e: done")
                    } else {
                        try await walk.run(server: server)
                        AppDefaults.current.synchronize()
                        print("e2e: first run done")
                    }
                    exit(0)
                } catch {
                    print("e2e: \(error)")
                    try? walk.picture(value("--keys").map { "99-keys-\($0)-stopped" }
                        ?? (again ? "99-again-stopped" : "99-where-it-stopped"))
                    exit(1)
                }
            }
        } else if let server = value("--server"), store.phase != .signedIn {
            store.actions.submitServer(server)
        }
        return driver
    }
}

@MainActor
private struct Walk {
    let store: MacStore
    let folder: URL
    let control: String

    struct Failure: Error, CustomStringConvertible { let description: String }

    private var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MacDelegate.mainWindow) == true }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private func wait(_ what: String, _ seconds: Double = 60, _ check: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 10) {
            if check() { print("e2e: \(what)"); return }
            await pause(0.1)
        }
        throw Failure(description: "waited \(Int(seconds)) s for: \(what); phase \(store.phase), "
            + "connection \(store.connection), \(store.transcript.messages.count) messages, \(keyboardNow)")
    }

    /// Who has the keyboard, for a failure.
    private var keyboardNow: String {
        let responder = window?.firstResponder
        let owner = (responder as? NSTextView)?.delegate
        return "keyboard in \(responder.map { "\(type(of: $0))" } ?? "nothing") of \(owner.map { "\(type(of: $0))" } ?? "-"), "
            + "renaming \(store.renaming ?? "none")"
    }

    func picture(_ name: String, sheet: Bool = false) throws {
        guard let window else { throw Failure(description: "no window") }
        try PictureRunner.capture(sheet ? window.attachedSheet ?? window : window, to: folder, name: name)
    }

    /// Asks the open page what it shows, and pictures it twice: as the window server has it, and as
    /// WebKit draws it on request. Returns the pictures that came out blank.
    private func openedPage(_ round: Int) async throws -> [String] {
        let name = round == 1 ? "11-artifact-open" : "11-artifact-open-\(round)"
        // First, three seconds in and with nothing asked of the page. The first web view of a run can take
        // longer than that to start (didStartProvisionalNavigation after 4.6 s), which is what made these
        // captures blank: the sheet shows progress meanwhile.
        await pause(3)
        let sinceOpen = SealedWebView.latest
        try picture("\(name)-early", sheet: true)
        print("e2e: page \(round): after 3 s, loaded \(sinceOpen?.progress == .loaded), "
            + "window visible \(sinceOpen?.webView.window?.occlusionState.contains(.visible) == true), "
            + "window picture \(String(format: "%.4f", inkOfPicture("\(name)-early"))) dark")
        var sealed: SealedWebView?
        func log() { for event in sealed?.events ?? [] { print("e2e: page \(round): \(event)") } }
        do {
            try await wait("the sealed page has loaded", 30) {
                sealed = SealedWebView.latest
                return sealed?.progress == .loaded && sealed?.webView.window === window?.attachedSheet
            }
        } catch {
            log()
            throw error
        }
        guard let sealed else { throw Failure(description: "no sealed view") }
        let view = sealed.webView!

        let script = """
            const frame = await Promise.race([
              new Promise(ok => requestAnimationFrame(() => requestAnimationFrame(() => ok('drawn')))),
              new Promise(ok => setTimeout(() => ok('no frame in 5 s'), 5000))]);
            const box = document.querySelector('h1').getBoundingClientRect();
            return JSON.stringify({text: document.body.innerText, window: [innerWidth, innerHeight],
              heading: [box.x, box.y, box.width, box.height], visibility: document.visibilityState, frame: frame});
            """
        var said: String?
        view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): said = "\(value)"
            case .failure(let error): said = "error: \(error)"
            }
        }
        try await wait("the page says what it shows", 15) { said != nil }
        let answer = said ?? ""
        log()
        print("e2e: page \(round): \(answer)")
        print("e2e: page \(round): view \(view.frame) in \(view.superview?.bounds ?? .zero), hidden \(view.isHiddenOrHasHiddenAncestor), "
            + "window visible \(view.window?.occlusionState.contains(.visible) == true)")
        for expected in ["A page from the assistant", "Script ran in the sealed view", "\"visibility\":\"visible\"", "\"frame\":\"drawn\""] {
            try check("the page answered with \(expected)", answer.contains(expected))
        }
        try check("the page has a size", view.bounds.width > 300 && view.bounds.height > 200)

        var image: NSImage?
        var problem: String?
        view.takeSnapshot(with: nil) { taken, error in
            image = taken
            problem = error.map { "\($0)" }
        }
        try await wait("WebKit's own picture of the page", 15) { image != nil || problem != nil }
        guard let drawn = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) else {
            throw Failure(description: "no snapshot: \(problem ?? "empty")")
        }
        try png.write(to: folder.appendingPathComponent("\(name)-webkit.png"))

        // A second for the window server to have what WebKit drew.
        await pause(1)
        try picture(name, sheet: true)
        var blank: [String] = []
        for (which, ink) in [("webkit", Self.ink(drawn, below: 0)), ("window", inkOfPicture(name))] {
            print("e2e: page \(round): \(which) picture, \(String(format: "%.4f", ink)) of its points are dark")
            if ink < 0.002 { blank.append("\(which) \(round)") }
        }
        return blank
    }

    /// The dark points of a picture of the sheet, under its title.
    private func inkOfPicture(_ name: String) -> Double {
        NSImage(contentsOf: folder.appendingPathComponent("\(name).png"))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil).map { Self.ink($0, below: 0.1) } ?? 0
    }

    /// The share of dark points in a picture, leaving out its top `below` (the sheet's title).
    private static func ink(_ image: CGImage, below: Double) -> Double {
        let picture = NSBitmapImageRep(cgImage: image)
        var dark = 0, all = 0
        for y in stride(from: Int(Double(picture.pixelsHigh) * below), to: picture.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: picture.pixelsWide, by: 3) {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                all += 1
                if color.alphaComponent > 0.5, color.redComponent < 0.5, color.greenComponent < 0.5 { dark += 1 }
            }
        }
        return all == 0 ? 0 : Double(dark) / Double(all)
    }

    /// The window in light and dark, then small with large text, and back.
    private func looks(_ name: String) async throws {
        guard let window else { throw Failure(description: "no window") }
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await pause(0.8)
            try picture("\(name)-\(look)")
        }
        AppDefaults.current.set(TextSize.larger.rawValue, forKey: "textSize")
        window.setFrame(NSRect(x: 0, y: 40, width: 760, height: 552), display: true)
        for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await pause(1.2)
            try picture("\(name)-large-min-\(look)")
        }
        NSApp.appearance = nil
        AppDefaults.current.removeObject(forKey: "textSize")
        window.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        await pause(0.8)
    }

    @discardableResult
    private func ask(_ action: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        guard let url = URL(string: control + "/" + action) else { throw Failure(description: "no control address") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 150
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(description: "control \(action) failed") }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func shown(_ id: String) async throws {
        store.select(id)
        try await wait("chat \(id) is shown") {
            store.transcript.chat == id && store.transcript.phase == .ready && !store.transcript.messages.isEmpty
        }
        await pause(1)
    }

    private func row(_ id: String) -> ChatRowState? { store.sidebar.chats.first { $0.id == id } }

    private var lastUser: MessageState? { store.transcript.messages.last { $0.role == .user } }

    private var idle: Bool { !store.composer.streaming }

    private var inSearch: Bool { (window?.firstResponder as? NSTextView)?.delegate is NSSearchField }

    private var composerField: ComposerTextView.TextView? {
        func find(_ view: NSView) -> ComposerTextView.TextView? {
            view as? ComposerTextView.TextView ?? view.subviews.lazy.compactMap(find).first
        }
        return window?.contentView.flatMap(find)
    }

    private func check(_ what: String, _ holds: Bool) throws {
        guard holds else { throw Failure(description: what) }
        print("e2e: \(what)")
    }

    /// Tab to a radio button and an arrow: the choice moves. Says whether it did.
    private func arrows(_ ask: String, _ field: String) async {
        guard let window else { return }
        func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false,
                                               keyCode: code) else { return }
            NSApp.sendEvent(event)
        }
        // As after a user's click, so that the message field leaves the keyboard where it is put.
        store.keyboard.userActed()
        window.makeFirstResponder(nil)
        for tab in 1...40 {
            press(48, "\t")
            await pause(0.2)
            press(125, "\u{F701}", [.numericPad, .function])
            await pause(0.2)
            if let chosen = store.answers[ask]?.chosen[field] {
                print("e2e: an arrow key chose \(chosen.sorted()) after \(tab) tabs")
                return
            }
        }
        print("e2e: no arrow key reached the radio buttons")
    }

    /// Where the keyboard goes, and that one chat's typing cannot be undone into another.
    private func keyboard(_ main: String, _ other: String) async throws {
        store.columns = .detailOnly
        await pause(1)
        store.showSearch()
        try await wait("search reaches a hidden sidebar") { inSearch }
        try await shown(other)
        try check("choosing a chat leaves the keyboard in the search", inSearch)

        store.columns = .detailOnly
        await pause(1)
        store.startRename(main)
        try await wait("rename reaches a hidden sidebar") {
            (window?.firstResponder as? NSTextView)?.delegate is NSTextField && !inSearch
        }
        await pause(0.5)
        try picture("25b-rename-from-hidden-sidebar")
        store.renaming = nil

        store.newChat()
        try await wait("a new chat takes the keyboard") { window?.firstResponder is ComposerTextView.TextView }
        composerField?.insertText("typed in the new chat", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("the typing is its draft") { store.drafts[nil] == "typed in the new chat" }
        try check("it can be undone there", composerField?.undoManager?.canUndo == true)
        try await shown(main)
        try check("and not in another chat", composerField?.undoManager?.canUndo == false && !store.drafts[main].contains("typed in the new chat"))
        store.drafts[nil] = ""
    }

    /// Edit, try again, the other version, rename, move, search, attach, delete and an approval.
    private func more(_ seed: [String: Any]) async throws {
        guard let main = seed["main"] as? String, let project = seed["project"] as? String,
              let spare = seed["spare"] as? [String], spare.count == 3 else { throw Failure(description: "no seeded ids") }

        // A downloaded file is marked as from the internet (the attribute macOS reads).
        let marked = FileManager.default.temporaryDirectory.appendingPathComponent("cerea-e2e-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: marked)
        try LiveSystem.quarantine(marked)
        try check("a downloaded file is quarantined", getxattr(marked.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        try? FileManager.default.removeItem(at: marked)

        try await shown(main)
        try await looks("20-seeded-chat")
        guard let question = lastUser else { throw Failure(description: "no message to edit") }
        store.startEdit(question)
        await pause(0.8)
        try picture("21-editing")
        store.editText = "Question number 3, asked better"
        try await answer(["content": ["A better answer."], "finishReason": "stop"], in: main)
        try check("the edit was taken", store.actions.edit(question.id, store.editText))
        store.editing = nil
        try await wait("the edit got its reply") { replyText.contains("A better answer.") && idle }
        await pause(1.5)
        try picture("22-edited")

        guard let reply = store.lastReply else { throw Failure(description: "no reply to try again") }
        try await answer(["content": ["A second try."], "finishReason": "stop"], in: main)
        store.actions.retry(reply)
        try await wait("try again wrote another version") {
            idle && replyText.contains("A second try.") && store.transcript.messages.last?.branch?.count == 2
        }
        await pause(1)
        try picture("23-retried")
        store.actions.showBranch(store.transcript.messages.last!.id, -1)
        try await wait("the version before") { replyText.contains("A better answer.") }
        if let edited = lastUser, edited.branch != nil {
            store.actions.showBranch(edited.id, -1)
            try await wait("the question before the edit") { lastUser?.text == "Question number 3" }
        } else {
            throw Failure(description: "the edited message has no versions")
        }
        await pause(1)
        try picture("24-other-branch")

        store.startRename(main)
        await pause(1)
        try picture("25-renaming")
        store.renaming = nil
        store.actions.rename(main, "Marmalade, renamed")
        try await wait("renamed") { row(main)?.title == "Marmalade, renamed" }

        try await wait("the project is listed") { store.sidebar.projects.contains { $0.id == project } }
        store.actions.move(spare[0], project)
        store.openProjects.insert(project)
        try await wait("moved to the project") { row(spare[0])?.projectID == project }
        await pause(1.5)
        try picture("26-renamed-and-moved")
        try await shown(spare[0])
        store.openProjects.remove(project)
        await pause(0.8)
        try picture("27-project-closed")

        store.showSearch()
        store.search = "renamed"
        try await wait("the search finds it") { store.sidebar.results?.contains { $0.id == main } == true }
        await pause(1)
        try picture("28-search")
        store.search = ""

        store.newChat()
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("cerea-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let notes = data.appendingPathComponent("shopping list.txt")
        try Data("oranges\nsugar\n".utf8).write(to: notes)
        store.attach([notes, data])
        try await wait("the file is uploaded and the folder is refused") {
            store.composer.attachments.count == 1 && store.composer.attachments[0].uploading == false
                && store.composer.attachments[0].failed == nil && store.hint != nil
        }
        await pause(1)
        try await looks("29-attached")
        try await shown(main)
        try check("another chat doesn't have the file", store.composer.attachments.isEmpty)
        store.newChat()
        try await wait("the file waits where it was attached") { store.composer.attachments.count == 1 }
        store.hint = nil
        try await answer(["content": ["I read the list."], "finishReason": "stop"])
        send("What is on the list?")
        try await wait("the file went with its message") {
            idle && replyText.contains("I read the list.")
                && lastUser?.blocks.contains { if case .files = $0 { true } else { false } } == true
        }
        await pause(1.5)
        try picture("30-sent-with-file")

        store.actions.delete(spare[1])
        try await wait("deleted") { row(spare[1]) == nil }

        try await ask("approvals")
        let start = "{\"prompt\":\"Tidy the build folder\",\"deviceId\":\"ffffffffffffffffffffffff\",\"workspaceId\":\"w\"}"
        for (round, refuse) in [(1, false), (2, true)] {
            store.newChat()
            // An earlier step picked another model: this one calls tools.
            store.actions.selectModel("test-org/test-model")
            try await answer(["content": [], "toolCalls": [["id": "call-a\(round)", "name": "agent_start", "arguments": start]],
                              "finishReason": "tool_calls"])
            send("Start an agent, round \(round)")
            var waiting: ApprovalState?
            try await wait("an approval waits for the user") {
                waiting = blocks.compactMap { if case .approval(let a) = $0, a.status == .open { a } else { nil } }.first
                return waiting != nil
            }
            await pause(1.5)
            if round == 1 { try await looks("31-approval") }
            guard let waiting, let action = waiting.actions.first(where: { refuse ? $0.role == .deny : $0.role == .primary })
            else { throw Failure(description: "no button to press") }
            try await answer(["content": ["Round \(round) over."], "finishReason": "stop"])
            store.actions.answer(waiting.id, action.id, [:])
            try await wait("the answered approval is on screen") {
                idle && replyText.contains("Round \(round) over.")
                    && blocks.contains { if case .approval(let a) = $0, case .answered = a.status { true } else { false } }
            }
            await pause(1.5)
            try picture(refuse ? "33-approval-denied" : "32-approval-allowed")
        }
    }

    /// A server with a certificate of its own: refused, trusted, used, then the certificate changes.
    func certificate(server: String) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)

        var asked: CertificateState? {
            if case .setup(let setup) = store.phase { setup.certificate } else { nil }
        }
        store.actions.submitServer(server)
        try await wait("an unknown certificate is asked about") { asked?.changed == false }
        await pause(1)
        try picture("50-certificate-unknown")
        store.actions.cancelSetup()
        try await wait("turned down, nothing is signed in") {
            if case .setup(let setup) = store.phase { setup.certificate == nil } else { false }
        }

        store.actions.submitServer(server)
        try await wait("asked again") { asked != nil }
        store.actions.trustCertificate()
        try await wait("trusted, and signed in through the browser step", 90) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.sidebar.chats.isEmpty
        }
        store.select(nil)
        let words = (0..<30).map { "word-\($0) " }
        try await answer(["content": words, "chunkDelayMs": 150, "finishReason": "stop"])
        send("Tell me something over HTTPS")
        try await wait("a reply streams over the trusted connection") { store.composer.streaming && replyText.contains("word-3") }
        try await wait("and finishes") { idle && replyText.contains("word-29") }
        await pause(1)
        try picture("51-certificate-trusted")

        try await ask("swap")
        try await wait("another certificate is refused", 90) { asked?.changed == true && asked?.previous != nil }
        try check("the two fingerprints differ", asked?.previous != asked?.fingerprint)
        await pause(1)
        try picture("52-certificate-swapped")
        store.actions.cancelSetup()
        try await wait("turned down, the server can't be reached", 90) {
            store.phase == .signedIn && store.connection != .online
        }
        store.actions.signOut()
        try await wait("signed out") { if case .setup = store.phase { true } else { false } }
    }

    private var inComposer: Bool { window?.firstResponder is ComposerTextView.TextView }

    /// Holds for two seconds: a late move of the keyboard would get by a single look.
    private func stays(_ what: String, _ check: () -> Bool) async throws {
        for _ in 0..<20 {
            guard check() else { throw Failure(description: "\(what): no longer, \(keyboardNow)") }
            await pause(0.1)
        }
        print("e2e: \(what)")
    }

    private func composerHasKeyboard(_ when: String) async throws {
        try await wait("\(when) the keyboard is in the composer", 10) { inComposer }
        try await stays("\(when) it stays there") { inComposer }
    }

    /// A key, through the app's event loop as a real one.
    private func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let window, let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// A click, `left` and `top` from the window's top left corner.
    private func click(_ left: CGFloat, _ top: CGFloat) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let window, let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: left, y: window.frame.height - top), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// A relaunch: where the keyboard is at launch, after New Chat, and what keeps it.
    func keys(navigation: Bool) async throws {
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        try check("macOS keyboard navigation is \(navigation ? "on" : "off")", NSApp.isFullKeyboardAccessEnabled == navigation)
        try await wait("signed in at once") { store.phase == .signedIn && store.sidebar.phase == .loaded }
        try await wait("the last chat is open again") {
            store.selection != nil && store.transcript.chat == store.selection && !store.transcript.messages.isEmpty
        }
        let main = store.selection!
        try await composerHasKeyboard("at launch")
        try picture("60-keys-\(navigation ? "on" : "off")-launch")

        press(45, "n", .command)
        try await wait("Command-N makes a new chat") { store.selection == nil }
        try await composerHasKeyboard("in a new chat")
        try picture("61-keys-\(navigation ? "on" : "off")-new-chat")

        // A chat is clicked in the sidebar: rows are looked for down its left side.
        var top: CGFloat = 90
        while store.selection == nil, top < 500 {
            click(90, top)
            await pause(0.4)
            top += 18
        }
        try check("a chat was clicked in the sidebar", store.selection != nil)
        let clicked = store.selection
        try await wait("the clicked chat is shown") {
            store.transcript.chat == store.selection && store.transcript.phase == .ready
        }
        try await stays("choosing a chat leaves the keyboard in the sidebar") { !inComposer }
        // Down and back up, or up and back down from the last chat.
        let down = (clicked.flatMap { store.chatOrder.firstIndex(of: $0) } ?? 0) + 1 < store.chatOrder.count
        let arrows: [(code: UInt16, key: String)] = [(125, "\u{F701}"), (126, "\u{F700}")]
        let there = arrows[down ? 0 : 1], back = arrows[down ? 1 : 0]
        press(there.code, there.key, [.numericPad, .function])
        try await wait("an arrow key moves to the next chat") { store.selection != clicked }
        press(back.code, back.key, [.numericPad, .function])
        try await wait("and the other arrow moves back") { store.selection == clicked }
        // Return renames only while the list has the keyboard.
        press(36, "\r")
        try await wait("Return in the sidebar renames the chat") { store.renaming == clicked }
        store.renaming = nil
        await pause(1)
        press(45, "n", .command)
        try await wait("Command-N from the sidebar") { store.selection == nil }
        try await composerHasKeyboard("from the sidebar")

        // New Chat again while the keyboard is on nothing.
        window?.makeFirstResponder(nil)
        press(45, "n", .command)
        try await composerHasKeyboard("after New Chat on a new chat")

        press(3, "f", .command)
        try await wait("Command-F reaches the search") { inSearch }
        try await shown(main)
        try await stays("search keeps the keyboard when a chat is shown") { inSearch }

        let other = store.chatOrder.first { $0 != main } ?? main
        var renaming: Bool { (window?.firstResponder as? NSTextView)?.delegate is NSTextField && !inSearch }
        store.startRename(main)
        try await wait("rename takes the keyboard") { renaming }
        await pause(1.5)
        try await shown(other)
        try await stays("rename keeps the keyboard when a chat is shown") { renaming && store.renaming == main }
        store.renaming = nil

        // A new request for the message field while a sheet is open.
        try await shown(main)
        store.shownArtifact = ArtifactState(id: "keys", title: "Notes", kind: "code", content: "one\ntwo\n")
        var sheetHasKeyboard: Bool { window?.attachedSheet != nil && NSApp.keyWindow === window?.attachedSheet }
        try await wait("a sheet has the keyboard") { sheetHasKeyboard }
        store.focusComposer += 1
        try await stays("the sheet keeps the keyboard when the message field is asked for") { sheetHasKeyboard }
        store.shownArtifact = nil
        try await wait("the sheet is closed") { window?.attachedSheet == nil }
        try await composerHasKeyboard("after the sheet")
    }

    /// The second run: signed in, on the chat left open, with what was typed.
    func again(server: String) async throws {
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        try await wait("signed in at once") { store.phase == .signedIn && store.sidebar.phase == .loaded }
        try await wait("the last chat is open again") {
            store.selection != nil && store.transcript.chat == store.selection && !store.transcript.messages.isEmpty
        }
        try await wait("what was typed is still there") { store.drafts[store.selection] == "Not sent yet" }
        try await composerHasKeyboard("at relaunch")
        await pause(1.5)
        try picture("40-relaunched")
        store.actions.signOut()
        try await wait("signed out again") { if case .setup = store.phase { true } else { false } }
        await pause(1)
        try picture("41-after-sign-out")

        // Signed in again after a click, as a user would be.
        click(600, 300)
        await pause(0.5)
        store.actions.submitServer(server)
        try await wait("signed in again", 90) { store.phase == .signedIn && store.sidebar.phase == .loaded }
        try await composerHasKeyboard("after signing in again")
        store.actions.signOut()
        try await wait("signed out at the end") { if case .setup = store.phase { true } else { false } }
    }

    /// What the model answers next: in `chat` when it has a script of its own, as seeded ones do.
    private func answer(_ scenario: [String: Any], in chat: String = "default") async throws {
        var scenario = scenario
        scenario["nonStreamContent"] = "A walk through the app"
        try await ask("scenario", ["key": chat, "scenario": scenario])
    }

    private var replyText: String {
        store.transcript.messages.last { $0.role == .assistant }?.text ?? ""
    }

    private var blocks: [BlockState] { store.transcript.messages.flatMap(\.blocks) }

    private func send(_ text: String) {
        store.drafts[store.selection] = text
        store.send()
    }

    func run(server: String) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        let seed = try await ask("seed")

        try await wait("signed out") { if case .setup = store.phase { true } else { false } }
        await pause(1)
        try picture("01-signed-out")
        store.actions.submitServer("http://127.0.0.1:9")
        try await wait("an address with no server says so") {
            if case .setup(let setup) = store.phase { setup.problem == .unreachable } else { false }
        }
        await pause(0.5)
        try picture("02-setup-error")

        store.actions.submitServer(server)
        try await wait("signed in through the browser step", 90) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.sidebar.chats.isEmpty
        }
        await pause(1)
        try await composerHasKeyboard("after signing in")
        let seeded = store.sidebar.chats.count
        print("e2e: \(seeded) chats listed")
        store.select(store.sidebar.chats.last?.id)
        try await wait("a seeded chat is shown") {
            store.transcript.chat == store.selection && store.transcript.phase == .ready && !store.transcript.messages.isEmpty
        }
        await pause(1.5)
        try picture("03-chats")

        store.select(nil)
        let words = (0..<60).map { "word-\($0) " }
        try await answer(["content": words, "chunkDelayMs": 250, "finishReason": "stop"])
        send("Tell me something slowly")
        try await wait("the reply is streaming") { store.composer.streaming && replyText.contains("word-5") }
        try picture("04-streaming")
        try await wait("the reply is finished") { !store.composer.streaming && replyText.contains("word-59") }
        await pause(1.5)
        try picture("05-finished")

        try await answer(["content": [], "errorStatus": 500, "errorMessage": "The model is not available."])
        send("Now fail")
        try await wait("a failed reply is shown") {
            !store.composer.streaming && blocks.contains { if case .failure = $0 { true } else { false } }
        }
        await pause(1)
        try picture("06-failed-reply")

        try await answer(["content": ["Here ", "is ", "the ", "stop ", "test. "] + words, "chunkDelayMs": 300,
                          "finishReason": "stop"])
        store.select(nil)
        send("Then stop")
        try await wait("streaming before stop") { store.composer.streaming && replyText.contains("word-2") }
        store.actions.stop()
        try await wait("stopped") {
            !store.composer.streaming && blocks.contains { if case .stopped = $0 { true } else { false } }
        }
        await pause(1)
        try picture("07-stopped")

        store.select(nil)
        let question: [String: Any] = ["questions": [["question": "Which colour?", "header": "Colour", "multiSelect": false,
                                                      "options": [["label": "Blue", "description": "Like the sea"],
                                                                  ["label": "Green", "description": "Like a field"]]]]]
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: question), as: UTF8.self)
        try await answer(["content": [], "toolCalls": [["id": "call-1", "name": "ask_user_question", "arguments": arguments]],
                          "finishReason": "tool_calls"])
        send("Ask me")
        var asked: QuestionState?
        try await wait("a question waits for the user") {
            asked = blocks.compactMap { if case .question(let q) = $0, q.status == .open { q } else { nil } }.first
            return asked != nil
        }
        await pause(1)
        try picture("08-question")
        if let asked, let field = asked.fields.first { await arrows(asked.id, field.id) }
        if let asked, let field = asked.fields.first, let allow = asked.actions.first(where: { $0.role != .deny }) {
            try await answer(["content": ["Blue it is."], "finishReason": "stop"])
            store.actions.answer(asked.id, allow.id, [field.id: ["Blue"]])
            try await wait("the answer got a reply") { replyText.contains("Blue it is.") && !store.composer.streaming }
            await pause(1)
            try picture("09-answered")
        }

        if store.composer.models.contains(where: { $0.id == "test-org/artifact-tags" }) {
            store.select(nil)
            await pause(0.5)
            store.actions.selectModel("test-org/artifact-tags")
            let page = "<!doctype html><body style=\"font:18px -apple-system;padding:30px;background:#fff;color:#123\">"
                + "<h1>A page from the assistant</h1><p id=p>Script not run</p>"
                + "<script>document.getElementById('p').textContent='Script ran in the sealed view';</script>"
            try await answer(["content": ["Here:\n\n", "<artifact identifier=\"p1\" type=\"html\" title=\"A small page\">\n",
                                          page, "\n</artifact>"], "finishReason": "stop"])
            send("Make a page")
            var made: ArtifactState?
            try await wait("an artifact card") {
                made = blocks.compactMap { if case .artifact(let a) = $0, a.complete { a } else { nil } }.first
                return made != nil && !store.composer.streaming
            }
            await pause(1)
            try picture("10-artifact-card")
            // Several times: a page that is drawn only now and then would get by once.
            var blank: [String] = []
            for round in 1...4 {
                store.shownArtifact = made
                blank += try await openedPage(round)
                store.shownArtifact = nil
                try await wait("the sheet is closed") { window?.attachedSheet == nil }
                await pause(0.5)
            }
            try check("the page was drawn every time, not: \(blank)", blank.isEmpty)
        } else {
            print("e2e: no artifact model, artifact not walked")
        }

        try await ask("down")
        try await wait("the app notices the server is gone", 90) { store.connection != .online }
        try picture("12-offline")
        // As a message sent in the moment before the app noticed.
        _ = store.actions.send("Are you there?")
        try await wait("a message that was not sent", 90) {
            blocks.contains { if case .failure(let f) = $0 { f.title != nil } else { false } }
        }
        await pause(1)
        try picture("13-not-sent")
        try await ask("up")
        // While another reply is written, what was not sent can't be tried again.
        try await wait("back online", 90) { store.connection == .online }
        try await answer(["content": (0..<20).map { "more-\($0) " }, "chunkDelayMs": 300, "finishReason": "stop"])
        send("Something else first")
        try await wait("Try Again waits for the reply") {
            store.composer.streaming && replyText.contains("more-2")
                && store.transcript.messages.contains { $0.retryBlocked && $0.role == .user }
        }
        await pause(0.5)
        try picture("13b-not-sent-while-replying")
        try await wait("that reply is finished") { !store.composer.streaming && replyText.contains("more-19") }
        try check("then it is offered", !store.transcript.messages.contains { $0.retryBlocked })
        try await answer(["content": ["Back again."], "finishReason": "stop"])
        if let unsent = store.transcript.messages.last(where: { $0.role == .user }) { store.actions.retry(unsent.id) }
        try await wait("try again sends it", 90) { replyText.contains("Back again.") && !store.composer.streaming }
        await pause(1.5)
        try picture("14-sent-again")

        try await more(seed)

        // Left open, with words not sent: the second run looks for both.
        if let main = seed["main"] as? String, let spare = (seed["spare"] as? [String])?.first {
            try await shown(main)
            store.drafts[main] = "Not sent yet"
            await pause(1)
            // Kept even if a check below stops the walk.
            AppDefaults.current.synchronize()
            try await keyboard(main, spare)
            // The second run starts on this chat.
            try await shown(main)
        }
    }
}
#endif
