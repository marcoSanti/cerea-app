#if DEBUG
import AppKit
import CereaCore
import PDFKit
import SwiftUI
import Vision
import WebKit

/// Debug builds only, for runs against a test server:
/// `--server <address>` connects to it, `--browser <program>` gets the sign-in address in place of
/// the browser, `--data <folder>` keeps everything there, and `--e2e <folder> --control <address>`
/// walks through the app, pictures its window and quits, still signed in; `--again` is the second
/// run, which starts from what the first one left; `--keys on|off` is a relaunch that checks where the
/// keyboard goes, with macOS keyboard navigation as said; `--certificate` walks through a self-signed server;
/// `--this-computer` connects this Mac with the galopin in the app and uses a folder of it in a chat;
/// `--agents` uses a coding agent on the computer that `run.mjs --agent` sets up;
/// `--real-data` looks at chats like a person's (`real-data.mjs`): Office files, a deck with deleted
/// versions, a long chat and a question left unanswered; `--opening` times the opening of a short chat
/// and of a heavy one, a profile run of its own (the `opening` job).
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
                // Here, not before: the app itself does not exist yet when the driver is made.
                PictureRunner.setAppIcon()
                let walk = Walk(store: store, folder: URL(fileURLWithPath: folder, isDirectory: true),
                                control: value("--control") ?? "")
                do {
                    if CommandLine.arguments.contains("--this-computer") {
                        try await walk.thisComputer(server: server, data: value("--data") ?? "")
                        print("e2e: this computer done")
                        // Quit as a user would, so that galopin is stopped on the way out. From the run loop:
                        // from inside this task, what the quit waits for could not run.
                        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.1)
                        return
                    } else if CommandLine.arguments.contains("--agents") {
                        try await walk.agentSessions(server: server)
                        print("e2e: agents done")
                    } else if CommandLine.arguments.contains("--opening") {
                        try await walk.openings(server: server)
                        print("e2e: opening done")
                    } else if CommandLine.arguments.contains("--real-data") {
                        try await walk.realData(server: server)
                        print("e2e: real data done")
                    } else if CommandLine.arguments.contains("--certificate") {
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
                    print("e2e: stopped, not: \(error)")
                    let computer = CommandLine.arguments.contains("--this-computer")
                    let agents = CommandLine.arguments.contains("--agents")
                    let realData = CommandLine.arguments.contains("--real-data")
                    try? walk.picture(value("--keys").map { "99-keys-\($0)-stopped" }
                        ?? (again ? "99-again-stopped" : computer ? "99-this-computer-stopped"
                            : agents ? "99-agents-stopped" : realData ? "99-real-data-stopped" : "99-where-it-stopped"))
                    // No galopin is left behind.
                    if computer { await MacDelegate.shutdown?() }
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

    /// Ends a run that hangs, saying what the app was doing: a frozen main thread reaches no limit of its own.
    private func giveUp(after seconds: Double, _ what: String) {
        let file = folder.appendingPathComponent("frozen-\(what.replacingOccurrences(of: " ", with: "-")).txt").path
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            print("e2e: \(what) took more than \(Int(seconds)) s")
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = [String(ProcessInfo.processInfo.processIdentifier), "2", "-mayDie", "-file", file]
            try? sample.run()
            sample.waitUntilExit()
            exit(1)
        }
    }

    /// Says when the main thread has not answered for 20 s, and keeps where it stood. `sample` can come
    /// back without a call graph, so `spindump` is asked too: it needs root, which a CI Mac gives.
    private func watchForFreezes(_ what: String) {
        let base = folder.appendingPathComponent("frozen-\(what)").path
        Thread.detachNewThread {
            var frozen = 0
            while true {
                let answered = DispatchSemaphore(value: 0)
                let asked = Date()
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 20) == .timedOut {
                    frozen += 1
                    print("e2e: FROZEN: the main thread has not answered for 20 s")
                    let pid = String(ProcessInfo.processInfo.processIdentifier)
                    for (tool, arguments) in [
                        ("/usr/bin/sudo", ["-n", "/usr/sbin/spindump", pid, "3", "-noBinary", "-file", "\(base)-\(frozen)-spindump.txt"]),
                        ("/usr/bin/sample", [pid, "2", "-file", "\(base)-\(frozen)-sample.txt"]),
                    ] {
                        let process = Process()
                        process.executableURL = URL(fileURLWithPath: tool)
                        process.arguments = arguments
                        guard (try? process.run()) != nil else { continue }
                        process.waitUntilExit()
                    }
                    answered.wait()
                    print("e2e: FROZEN: it answered again after \(Int(Date().timeIntervalSince(asked))) s")
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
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

    /// A document the assistant wrote is edited as it reads (the formatted editor), and saved: what
    /// was typed is in the new version and the rest is as it was written.
    private func editedDocument() async throws {
        try await answer(["content": ["<artifact identifier=\"walk-notes\" type=\"markdown\" title=\"Walk notes\">\n",
                                      "# Walk notes\n\n* one\n* two\n\nSetext\n------", "\n</artifact>"], "finishReason": "stop"])
        send("Write notes")
        var notes: Artifact? { store.transcript.items.artifact("walk-notes") }
        try await wait("a document") { notes?.latest.complete == true && !store.composer.streaming }
        guard store.documentCalls, let written = notes?.latest.content else {
            print("e2e: no document calls, editing not walked")
            return
        }
        store.open(.artifact("walk-notes"))
        await pause(1)
        store.startEditing("walk-notes")
        try await wait("the formatted editor shows the document", 30) {
            EditorSurface.latest?.webView?.window === window && EditorSurface.latest?.webView?.alphaValue == 1
        }
        await pause(1)
        try picture("10-editing-document")
        try check("opening it changed nothing", store.editor?.dirty == false && store.editor?.text == written)
        var typed = false
        EditorSurface.latest?.webView.callAsyncJavaScript("""
            const p = Array.from(document.querySelectorAll('.ProseMirror li p')).pop();
            const range = document.createRange(); range.selectNodeContents(p); range.collapse(false);
            document.querySelector('.ProseMirror').focus();
            getSelection().removeAllRanges(); getSelection().addRange(range);
            return document.execCommand('insertText', false, ' typed');
            """, arguments: [:], in: nil, in: .page) { result in typed = (try? result.get()) as? Bool == true }
        try await wait("words are typed in the document", 15) { typed }
        // At once: the save asks the page for what it holds.
        let saved = await store.editor?.save()
        try check("the document is saved", saved == true)
        let expected = written.replacingOccurrences(of: "* two", with: "* two typed")
        try check("the typed words are in place and the rest is as written, not: \(store.editor?.text ?? "")",
                  store.editor?.text == expected)
        store.endEditing(saving: true)
        try await wait("the chat has the new version") { notes?.versions.count == 2 && notes?.latest.content == expected }
        store.closePage()
    }

    /// The page takes the whole pane and gives it back, and is the same page all along.
    private func enlargedPage() async throws {
        guard let page = SealedWebView.latest, let view = page.webView else { throw Failure(description: "no page") }
        let beside = view.bounds.width
        try check("the page leaves room for the chat", beside < (window?.frame.width ?? 0) * 0.75)
        store.artifactFills = true
        try await wait("the page is enlarged") { view.bounds.width > beside + 200 }
        await pause(1)
        try picture("11-artifact-enlarged")
        store.artifactFills = false
        try await wait("the page is beside the chat again") { abs(view.bounds.width - beside) < 2 }
        try check("it is the same page", SealedWebView.latest === page && page.progress == .loaded)
        guard let window else { return }
        let frame = window.frame
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 760, height: 552), display: true)
        await pause(1)
        try picture("11-artifact-small-window")
        window.setFrame(frame, display: true)
        await pause(0.5)
    }

    /// Asks the open page what it shows, and pictures it twice: as the window server has it, and as
    /// WebKit draws it on request. Returns the pictures that came out blank.
    private func openedPage(_ round: Int) async throws -> [String] {
        let name = round == 1 ? "11-artifact-open" : "11-artifact-open-\(round)"
        // First, three seconds in and with nothing asked of the page. The first web view of a run can take
        // longer than that to start (didStartProvisionalNavigation after 4.6 s), which is what made these
        // captures blank: the panel shows progress meanwhile.
        await pause(3)
        let sinceOpen = SealedWebView.latest
        try picture("\(name)-early")
        print("e2e: page \(round): after 3 s, loaded \(sinceOpen?.progress == .loaded), "
            + "window visible \(sinceOpen?.webView.window?.occlusionState.contains(.visible) == true), "
            + "window picture \(String(format: "%.4f", sinceOpen.map { inkOfPicture("\(name)-early", of: $0.webView) } ?? 0)) dark")
        var sealed: SealedWebView?
        func log() { for event in sealed?.events ?? [] { print("e2e: page \(round): \(event)") } }
        do {
            try await wait("the sealed page has loaded", 30) {
                sealed = SealedWebView.latest
                return sealed?.progress == .loaded && sealed?.webView.window === window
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
        try picture(name)
        var blank: [String] = []
        for (which, ink) in [("webkit", Self.ink(drawn)), ("window", inkOfPicture(name, of: view))] {
            print("e2e: page \(round): \(which) picture, \(String(format: "%.4f", ink)) of its points are dark")
            if ink < 0.002 { blank.append("\(which) \(round)") }
        }
        return blank
    }

    /// The dark points of the page in a picture of the window.
    private func inkOfPicture(_ name: String, of page: NSView) -> Double {
        guard let window = page.window, let image = NSImage(contentsOf: folder.appendingPathComponent("\(name).png"))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let place = page.convert(page.bounds, to: nil), size = window.frame.size
        let scale = Double(image.width) / size.width
        let part = CGRect(x: place.minX * scale, y: (size.height - place.maxY) * scale,
                          width: place.width * scale, height: place.height * scale)
        return image.cropping(to: part).map { Self.ink($0) } ?? 0
    }

    /// The share of dark points in a picture.
    private static func ink(_ image: CGImage) -> Double {
        let picture = NSBitmapImageRep(cgImage: image)
        var dark = 0, all = 0
        for y in stride(from: 0, to: picture.pixelsHigh, by: 3) {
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
        store.projectsOpen = true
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

        store.actions.delete(spare[1], .nothing)
        try await wait("deleted") { row(spare[1]) == nil }

        try await ask("approvals")
        let start = "{\"prompt\":\"Tidy the build folder\",\"deviceId\":\"a-paired-box\",\"workspaceId\":\"w\"}"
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
        store.agents.start = AgentStart()
        var sheetHasKeyboard: Bool { window?.attachedSheet != nil && NSApp.keyWindow === window?.attachedSheet }
        try await wait("a sheet has the keyboard") { sheetHasKeyboard }
        store.focusComposer += 1
        try await stays("the sheet keeps the keyboard when the message field is asked for") { sheetHasKeyboard }
        store.agents.start = nil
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
                if let made { store.show(made) }
                blank += try await openedPage(round)
                if round == 1 { try await enlargedPage() }
                weak var page = SealedWebView.latest?.webView
                store.closePage()
                try await wait("the page is closed") { page?.window == nil }
                for _ in 0..<50 where page != nil { await pause(0.1) }
                print("e2e: page \(round): its web view is \(page == nil ? "gone" : "STILL THERE after 5 s")")
                await pause(0.5)
            }
            try check("the page was drawn every time, not: \(blank)", blank.isEmpty)
            try await editedDocument()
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
        try await selectingText()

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

// MARK: Selecting text

extension Walk {
    /// A chat's text is selectable only where the pointer is or was pressed: moved and pressed as by a
    /// user, on a paragraph, a code block and a table cell.
    fileprivate func selectingText() async throws {
        print("e2e: selecting text")
        guard let window else { throw Failure(description: "selecting text: no window") }
        try check("selecting text: not every text is selectable all the time",
                  !SelectableWhenPointed.alwaysSelectable && !NSWorkspace.shared.isVoiceOverEnabled)
        // Four blocks are one part (`PointedSelection.parts`): each of the four texts begins its own.
        let filler = { (lines: ClosedRange<Int>) in lines.map { "Filler line \($0).\n\n" }.joined() }
        let reply = filler(1...28) + "Quince marmalade sets firmly when measured twice.\n\n" + filler(29...31)
            + "```swift\nlet harvest = 4096 // walnut\n```\n\n" + filler(32...34)
            + "```\nquinoa" + String(repeating: " wide", count: 60) + "\n```\n\n"
            + "| Crate | Count |\n| --- | --- |\n| tangerine basket | 7 |\n\n" + filler(35...35)
            + (1...4).map { "Closing line \($0)." }.joined(separator: "\n\n")
        store.select(nil)
        await pause(0.5)
        try await answer(["content": [reply], "finishReason": "stop"])
        send("Text to select")
        try await wait("selecting text: the reply is there") { idle && replyText.contains("Closing line 4.") }
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = nil }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await pause(1.5)

        let pasteboard = NSPasteboard.general
        let kept = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            pasteboard.clearContents()
            pasteboard.writeObjects(kept.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            })
        }

        // Beside the text, in the transcript's margin, level with the paragraph.
        let first = try place(of: "marmalade")
        let scroll = try transcript(at: NSPoint(x: first.midX, y: first.midY))
        let frame = scroll.convert(scroll.bounds, to: nil)
        let margin = NSPoint(x: frame.minX + 6, y: frame.midY)

        for (what, word) in [("a paragraph", "marmalade"), ("a code block", "harvest"),
                             ("a wide code block", "quinoa"), ("a table cell", "tangerine")] {
            pointer(margin)
            await pause(0.6)
            let text = try place(of: word)
            // Vision's box may begin 2 points before the text, where a press would miss it.
            let from = NSPoint(x: text.minX + 5, y: text.midY), to = NSPoint(x: text.maxX - 1, y: text.midY)
            let most = word.dropFirst(2)
            if word == "quinoa" {
                // It keeps to the column and scrolls sideways in it.
                var view = window.contentView?.hitTest(from), inner: NSScrollView?
                while let each = view, inner == nil { inner = each as? NSScrollView; view = each.superview }
                try check("selecting text: a wide code block scrolls in the column",
                          inner !== scroll && (inner?.documentView?.frame.width ?? 0) > (inner?.frame.width ?? 0) + 100
                          && inner.map { frame.contains($0.convert($0.bounds, to: nil)) } == true)
            }
            let around = text.insetBy(dx: -4, dy: -3)

            // Looks the same, and stays the same size, when it becomes selectable.
            let plain = try image(of: around)
            let size = scroll.documentView?.frame.size
            let hovers = SelectableWhenPointed.hovers, turns = SelectableWhenPointed.turns
            pointer(from)
            await pause(1)
            guard SelectableWhenPointed.hovers > hovers else {
                throw Failure(description: "selecting text: the pointer moved over \(what) and no text heard of it; "
                    + "this check needs pointer events, and this process may\(CGPreflightPostEventAccess() ? "" : " not") "
                    + "post them")
            }
            let rebuilt = SelectableWhenPointed.turns - turns
            print("e2e: selecting text: \(rebuilt) turns in 1 s over \(what)")
            try check("selecting text: \(what) became selectable, without flickering", (1...4).contains(rebuilt))
            let difference = Self.difference(plain, try image(of: around))
            print("e2e: selecting text: \(what) differs in \(String(format: "%.4f", difference)) of its pixels")
            try check("selecting text: \(what) has some ink to compare", Self.ink(plain) > 0.005)
            try check("selecting text: \(what) looks the same when selectable", difference <= 0.01
                      && scroll.documentView?.frame.size == size)

            drag(from, to)
            await pause(0.8)
            try check("selecting text: a drag selects in \(what)", copied()?.contains(most) == true)
            pointer(margin)
            await pause(0.8)
            try check("selecting text: \(what) keeps it when the pointer has left", copied()?.contains(most) == true)
        }

        // A press right after a scroll, without a move: the text that came under the pointer is not
        // selectable yet.
        guard let document = scroll.documentView else { throw Failure(description: "selecting text: no document") }
        // The hold goes to another text first, so that the paragraph is plain again.
        let other = try place(of: "tangerine")
        pointer(NSPoint(x: other.midX, y: other.midY))
        await pause(0.6)
        drag(NSPoint(x: other.midX, y: other.midY), NSPoint(x: other.midX + 1, y: other.midY))
        await pause(0.6)
        pointer(margin)
        await pause(0.6)
        let text = try place(of: "marmalade")
        // Past the part it is in, which would be selectable by then.
        let distance: CGFloat = 140
        let under = NSPoint(x: text.minX + 5, y: text.midY - distance)
        pointer(under)
        await pause(0.8)
        let clip = scroll.contentView
        let before = clip.bounds.origin.y
        let hovers = SelectableWhenPointed.hovers
        // What a scroll by hand says, so that the app takes this for one and does not go back to the end.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        defer { NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: before + (document.isFlipped ? -distance : distance)))
        scroll.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try check("selecting text: the transcript scrolled", abs(abs(clip.bounds.origin.y - before) - distance) < 1)
        await pause(0.3)
        let late = SelectableWhenPointed.lateTurns, prompt = SelectableWhenPointed.promptTurns
        drag(under, NSPoint(x: under.x + text.width - 6, y: under.y))
        await pause(0.8)
        let got = copied()
        try check("selecting text: a press right after a scroll selects (copied \(got ?? "nothing"), "
                  + "\(SelectableWhenPointed.lateTurns - late) turns too late for the press, "
                  + "\(SelectableWhenPointed.hovers - hovers) hovers since the scroll)",
                  got?.contains("marmalade") == true)
        // Else the text was selectable before the press, and this showed nothing.
        try check("selecting text: it was the press that made it selectable",
                  SelectableWhenPointed.promptTurns == prompt + 1)
        try picture("15-selected-text")
        pointer(margin)
        await pause(0.3)
    }

    /// Where the line holding `word` is, in the window's coordinates, as Vision reads it.
    private func place(of word: String) throws -> CGRect {
        guard let window else { throw Failure(description: "selecting text: no window") }
        try picture("15-selecting")
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try windowPicture(), options: [:]).perform([request])
        let lines = request.results ?? []
        guard let line = lines.first(where: { $0.topCandidates(1).first?.string.contains(word) == true }) else {
            let seen = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            throw Failure(description: "selecting text: \"\(word)\" is not read in the window, which reads: \(seen.prefix(1500))")
        }
        let box = line.boundingBox, size = window.frame.size
        return CGRect(x: box.minX * size.width, y: box.minY * size.height,
                      width: box.width * size.width, height: box.height * size.height)
    }

    private func windowPicture() throws -> CGImage {
        guard let image = NSImage(contentsOf: folder.appendingPathComponent("15-selecting.png"))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw Failure(description: "selecting text: no picture of the window")
        }
        return image
    }

    /// A part of the window as the window server shows it.
    private func image(of part: CGRect) throws -> CGImage {
        guard let window else { throw Failure(description: "selecting text: no window") }
        try picture("15-selecting")
        let whole = try windowPicture()
        let scale = Double(whole.width) / window.frame.width
        let pixels = CGRect(x: part.minX * scale, y: (window.frame.height - part.maxY) * scale,
                            width: part.width * scale, height: part.height * scale)
        guard let cut = whole.cropping(to: pixels.integral) else {
            throw Failure(description: "selecting text: the text is outside the picture")
        }
        return cut
    }

    /// The share of pixels that differ visibly.
    private static func difference(_ one: CGImage, _ other: CGImage) -> Double {
        guard one.width == other.width, one.height == other.height else { return 1 }
        let a = NSBitmapImageRep(cgImage: one), b = NSBitmapImageRep(cgImage: other)
        var differing = 0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent)
                    + abs(p.blueComponent - q.blueComponent) > 0.15 { differing += 1 }
            }
        }
        return Double(differing) / Double(max(1, a.pixelsWide * a.pixelsHigh))
    }

    private func transcript(at point: NSPoint) throws -> NSScrollView {
        var view = window?.contentView?.hitTest(point)
        while let each = view {
            if let scroll = each as? NSScrollView, let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height { return scroll }
            view = each.superview
        }
        throw Failure(description: "selecting text: no transcript that scrolls under the paragraph")
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: type == .mouseMoved ? 0 : 1,
            pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Moves the pointer itself, which is what hovering follows. Where the process may not post to
    /// the system, the cursor is put there and the app is told.
    private func pointer(_ point: NSPoint) {
        guard let window, let screen = NSScreen.screens.first else { return }
        let onScreen = window.convertPoint(toScreen: point)
        let global = CGPoint(x: onScreen.x, y: screen.frame.maxY - onScreen.y)
        if CGPreflightPostEventAccess() {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: global,
                    mouseButton: .left)?.post(tap: .cghidEventTap)
        } else {
            CGWarpMouseCursorPosition(global)
            mouse(.mouseMoved, point)
        }
    }

    /// Queued all at once: a text view takes the moves from the queue while it holds the main thread.
    private func drag(_ from: NSPoint, _ to: NSPoint) {
        mouse(.leftMouseDown, from)
        for step in 1...5 {
            let part = CGFloat(step) / 5
            mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
        }
        mouse(.leftMouseUp, to)
    }

    /// What Edit > Copy gives now, if anything.
    private func copied() -> String? {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        return pasteboard.string(forType: .string)
    }
}

// MARK: Real data

extension Walk {
    /// What is written in a picture of the window, as Vision reads it: a label of SwiftUI's has no
    /// view to ask.
    private func words(in name: String) throws -> String {
        guard let image = NSImage(contentsOf: folder.appendingPathComponent("\(name).png"))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Failure(description: "no picture \(name)") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// Pictures the window until what is written in it passes `holds`; the last picture stays.
    @discardableResult
    private func read(_ name: String, _ what: String, _ holds: (String) -> Bool) async throws -> String {
        var seen = ""
        for _ in 0..<12 {
            await pause(1)
            try picture(name)
            seen = try words(in: name)
            if holds(seen) { print("e2e: \(what)"); return seen }
        }
        throw Failure(description: "expected: \(what); the window reads: \(seen.prefix(1500))")
    }

    /// The text of every PDF on screen.
    private var pdfText: String {
        func find(_ view: NSView) -> [PDFView] { (view as? PDFView).map { [$0] } ?? view.subviews.flatMap(find) }
        return (window?.contentView.map(find) ?? []).compactMap { $0.document?.string }.joined(separator: "\n")
    }

    /// Chats like a person's, in a sign-in of its own.
    func realData(server: String) async throws {
        giveUp(after: 240, "real data")
        watchForFreezes("real-data")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        let seed = try await ask("realData")
        guard let office = seed["office"] as? String, let slides = seed["slides"] as? String,
              let long = seed["long"] as? String, let expired = seed["expired"] as? String,
              let heavy = seed["heavy"] as? String else {
            throw Failure(description: "real data: not seeded")
        }
        store.actions.submitServer(server)
        try await wait("signed in through the browser step", 90) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.composer.models.isEmpty
        }
        // First, while nothing else can have asked for anything.
        try await nobodyWaits(expired)
        // Before anything has read the chat.
        try await openingTime(heavy)
        try await officeFiles(office)
        try await prunedDeck(slides)
        try await longChat(long)
    }

    /// Times the opening of a chat long by its size: to its first messages on screen, and to the main
    /// thread being free again. One line to grep for; the limit is only there to catch a hang.
    private func openingTime(_ id: String) async throws {
        let start = Date()
        func since(_ date: Date) -> Int { Int(date.timeIntervalSince(start) * 1000) }
        store.select(id)
        while store.transcript.chat != id || store.transcript.messages.isEmpty {
            if since(Date()) > 10_000 { throw Failure(description: "OPEN long chat: no messages after 10 s") }
            await pause(0.005)
        }
        let first = store.transcript.messages.count
        // A turn of the run loop lays it out and draws it.
        await pause(0.001)
        window?.displayIfNeeded()
        let drawn = since(Date())
        // Free again: a second in which no pause of 10 ms came back late by 250 ms, which a loaded
        // machine's ordinary wake-ups do not. Printed only.
        var busy = Date()
        while Date().timeIntervalSince(busy) < 1 {
            let asked = Date()
            await pause(0.01)
            if Date().timeIntervalSince(asked) > 0.26 { busy = Date() }
            if since(Date()) > 20_000 { break }
        }
        let idle = since(busy)
        print("OPEN long chat: first messages drawn \(drawn) ms, main thread idle \(idle) ms, "
              + "\(first) messages first, \(store.transcript.messages.count) loaded")
        guard drawn <= 10_000 else { throw Failure(description: "OPEN long chat: over 10 s") }
        try await read("89-heavy-chat", "the heavy chat opens on its end") { $0.localizedCaseInsensitiveContains("alongside") }
    }

    /// A reply still says it waits for an answer to a question whose time is over: nobody is needed.
    private func nobodyWaits(_ id: String) async throws {
        let server = try await ask("waitingState", ["id": id])
        guard server["status"] as? String == "awaiting_input", server["asks"] as? Int == 0 else {
            throw Failure(description: "expired question: the seed should leave a reply awaiting_input and no open ask, "
                + "the server says \(server)")
        }
        try await shown(id)
        // The feed and the list of asks arrive after the sign-in.
        await pause(3)
        try picture("90-expired-question")
        let marked = store.sidebar.chats.filter { $0.mark == .waiting }.map(\.title)
        let sessions = store.knownSessions.filter { $0.mark == .needsYou }.count
        guard store.connection == .online, store.sidebar.waiting == 0, marked.isEmpty, sessions == 0 else {
            throw Failure(description: "expired question: the sidebar should count nobody who needs you; it counts "
                + "\(String(describing: store.sidebar.waiting)) chats and \(sessions) sessions, marked \(marked), "
                + "connection \(store.connection)")
        }
        let over = store.transcript.messages.last?.blocks.contains {
            if case .approval(let ask) = $0 { return ask.status == .expired }
            return false
        }
        guard over == true, store.composer.streaming else {
            throw Failure(description: "expired question: the chat should show it as over and offer to stop the reply, "
                + "its last reply is \(String(describing: store.transcript.messages.last))")
        }
        store.actions.stop()
        try await wait("the reply that waited in vain is stopped") { !store.composer.streaming }
        print("e2e: an expired question needs nobody")
    }

    /// Files a tool made open as the server's PDF of them, and as the Mac's preview where that fails.
    private func officeFiles(_ id: String) async throws {
        try await shown(id)
        try await wait("the server makes previews, and the chat lists its three Office files", 30) {
            store.offersPreviews
                && ["report.docx", "figures.xlsx", "slides.pptx"].allSatisfy { store.transcript.items.file($0) != nil }
        }
        let made = "Converted by the Gotenberg stand-in"
        store.open(.file("report.docx"))
        try await wait("the Word file is shown as the server's PDF, holding the converter's text", 30) {
            pdfText.contains(made) && pdfText.contains("document.docx")
        }
        try await read("91-word-preview", "the Word preview shows the converter's text and no note that it is simplified") {
            $0.localizedCaseInsensitiveContains("stand-in") && !$0.localizedCaseInsensitiveContains("simplified")
        }

        try await ask("converter", ["fail": true])
        store.open(.file("figures.xlsx"))
        try await read("92-excel-simplified", "with the converter failing, the Excel file says its preview is simplified") {
            $0.localizedCaseInsensitiveContains("simplified")
        }
        let asked = try await ask("converter", ["fail": false])["asked"] as? [String] ?? []
        guard asked.contains("document.docx"), asked.contains("document.xlsx") else {
            throw Failure(description: "the converter should have been asked for the Word and the Excel file, not \(asked)")
        }

        store.open(.file("slides.pptx"))
        try await wait("the PowerPoint file is shown as the server's PDF", 30) {
            pdfText.contains(made) && pdfText.contains("document.pptx")
        }
        await pause(1)
        try picture("93-powerpoint-preview")
        store.closePage()
    }

    /// The newest of twelve versions changes a deleted one: its whole text is read from the server.
    private func prunedDeck(_ id: String) async throws {
        try await shown(id)
        var deck: Artifact? { store.transcript.items.artifact("harbour-deck") }
        try await wait("the deck has 12 versions, the 11 before the newest deleted", 30) {
            deck?.versions.count == 12 && deck?.versions.filter(\.deleted).count == 11 && deck?.latest.deleted == false
        }
        store.open(.artifact("harbour-deck"))
        try await wait("the newest version, a change of a deleted one, has its whole text", 30) {
            deck?.latest.partial == false && deck?.latest.content.contains("Revision 12") == true
                && deck?.latest.content.contains("Next steps") == true
        }
        try await wait("the deck is drawn", 30) { SealedWebView.latest?.progress == .loaded }
        var said: String?
        SealedWebView.latest?.webView.callAsyncJavaScript(
            "return document.querySelector('.reveal .slides').textContent", arguments: [:], in: nil, in: .page
        ) { result in
            switch result {
            case .success(let value): said = "\(value)"
            case .failure(let error): said = "error: \(error)"
            }
        }
        try await wait("the deck's page says what it holds", 15) { said != nil }
        guard said?.contains("Harbour deck") == true, said?.contains("Revision 12") == true else {
            throw Failure(description: "the deck's preview should hold the newest text, not: \(said ?? "")")
        }
        print("e2e: the deck's preview holds the newest text")
        try await read("94-pruned-deck", "no note that the newest version can't be shown") {
            !$0.localizedCaseInsensitiveContains("builds on a deleted")
                && !$0.localizedCaseInsensitiveContains("whole text of this")
        }
        store.closePage()
    }

    /// A long chat with another answer in the middle: it opens, scrolls to both ends, and its
    /// artifact, made before the newest page of messages and changed twice since, is whole.
    private func longChat(_ id: String) async throws {
        try await shown(id)
        try await read("95-long-chat", "the long chat opens on its end") { $0.localizedCaseInsensitiveContains("lighthouse") }
        store.open(.artifact("tide-table"))
        var tide: Artifact? { store.transcript.items.artifact("tide-table") }
        try await wait("the earlier messages are read, and the artifact has its 3 versions", 60) {
            !store.transcript.hasEarlier && tide?.versions.count == 3
        }
        let content = tide?.latest.content ?? ""
        guard tide?.latest.partial == false, content.contains("# tide table"), content.contains("high = '06:40'"),
              content.contains("low = '12:55'") else {
            throw Failure(description: "the artifact's newest version should be whole, with both changes, not: \(content)")
        }
        print("e2e: the artifact's newest version is whole")
        try await read("96-long-chat-artifact", "the panel shows the newest version") {
            $0.localizedCaseInsensitiveContains("checked at the end")
        }
        store.closePage()
        let messages = store.transcript.messages
        guard messages.count >= 150, messages.contains(where: { $0.branch?.count == 2 }) else {
            throw Failure(description: "the branch should have its 150 messages, one with another answer, not "
                + "\(messages.count) with \(messages.filter { $0.branch != nil }.count) that have another")
        }
        print("e2e: all 150 messages of the branch are there, one with another answer")
        store.scrollTarget = messages.first?.id
        try await read("97-long-chat-top", "scrolled to the first message") { $0.localizedCaseInsensitiveContains("Marigold") }
        store.scrollTarget = messages.last?.id
        try await read("98-long-chat-back", "and back to the last one") { $0.localizedCaseInsensitiveContains("lighthouse") }
    }
}

// MARK: This computer

extension Walk {
    private var settings: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true && $0.isVisible }
    }

    private var computerNow: String {
        "this computer: \(store.computer.phase), busy \(store.computer.busy), "
            + "problem \(String(describing: store.computer.problem)), folders \(store.computer.folders), "
            + "on \(store.computer.foldersOn), galopin said \(store.computer.log.suffix(12)); "
            + "last reply \(replyText.prefix(600))"
    }

    /// As `wait`, saying also what became of this computer.
    private func computerWait(_ what: String, _ seconds: Double = 30, _ check: () -> Bool) async throws {
        do {
            try await wait(what, seconds, check)
        } catch {
            throw Failure(description: "\(error); \(computerNow)")
        }
    }

    /// The Settings window on This Computer, pictured. It stays open.
    private func pictureSettings(_ name: String) async throws {
        store.settingsTab = .computer
        settings?.makeKeyAndOrderFront(nil)
        await pause(0.8)
        guard let settings else { throw Failure(description: "no Settings window") }
        try PictureRunner.capture(settings, to: folder, name: name)
    }

    /// The items of the server's list of computers or connectors, as the web has them.
    private func listed(_ what: String) async throws -> [[String: Any]] {
        guard let items = try await ask(what)["items"] as? [[String: Any]] else {
            throw Failure(description: "the server gave no list of \(what)")
        }
        return items
    }

    private func listedComputer(_ id: String) async throws -> [String: Any]? {
        try await listed("computers").first { $0["id"] as? String == id }
    }

    /// The galopin processes that run from the app's own support directory, as `ps` has them.
    private func galopins(_ support: String) async -> [Int32] {
        await Task.detached {
            ComputerEnvironment.ps().filter { $0.command.contains(support + "/") }.map(\.pid)
        }.value
    }

    private func noGalopin(_ support: String, _ when: String) async throws {
        var left: [Int32] = []
        for _ in 0..<30 {
            left = await galopins(support)
            // An empty answer of `ps` itself proves nothing.
            let works = await Task.detached { ComputerEnvironment.ps().contains { $0.pid == getpid() } }.value
            if left.isEmpty && works { print("e2e: \(when) no galopin process is left"); return }
            await pause(0.5)
        }
        throw Failure(description: "\(when) galopin still runs, processes \(left)")
    }

    /// The model calls a tool in the chat, what has to be allowed is allowed on its card, and the reply
    /// says what the tool returned. Returns how many cards there were.
    @discardableResult
    private func toolTurn(_ tool: String, _ arguments: [String: Any], saying text: String, expecting: String,
                          card name: String? = nil) async throws -> Int {
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        try await answer(["content": ["The tool did not run."], "finishReason": "tool_calls",
                          "toolCalls": [["id": "call-\(tool)", "name": tool, "arguments": encoded]]])
        send(text)
        var cards: Set<String> = []
        var pictured = false
        for _ in 0..<450 {
            if !store.composer.streaming && replyText.contains(expecting) {
                print("e2e: the reply to \(tool) says \(expecting)")
                return cards.count
            }
            let open = blocks.compactMap { if case .approval(let a) = $0, a.status == .open { a } else { nil } }
            if let card = open.first(where: { !cards.contains($0.id) }),
               let allow = card.actions.first(where: { $0.role == .primary }) {
                cards.insert(card.id)
                if let name, !pictured {
                    await pause(1)
                    try picture(name)
                    pictured = true
                }
                print("e2e: allowed on the card “\(card.title)”")
                store.actions.answer(card.id, allow.id, [:])
            }
            await pause(0.1)
        }
        throw Failure(description: "waited 45 s for: the reply to \(tool) says \(expecting); \(computerNow)")
    }

    /// The real goose and Vibe, downloaded and installed from This Computer's own buttons.
    private func engines(_ computer: ComputerActions) async throws {
        for id in ["vibe", "goose"] {
            func engine() -> ComputerCoding.Engine? { store.computer.coding.engines.first { $0.id == id } }
            try check("\(id) is not installed yet", engine()?.installed == false)
            print("e2e: \(id) of the user's own: \(engine()?.elsewhere ?? "none")")
            computer.installEngine(id)
            try await computerWait("\(id) installs", 30) { engine()?.working != nil }
            try await computerWait("the install of \(id) ended", 600) { engine()?.working == nil }
            print("e2e: \(id): \(engine()?.note ?? "no note"), \(store.computer.problem.map { "\($0)" } ?? "no problem")")
            try check("\(id) is installed", engine()?.installed == true)
        }
        try await pictureSettings("67-computer-engines")
    }

    /// Connect, share a folder, read it in a chat, a refused write, stop and start, disconnect, and
    /// quit while connected.
    func thisComputer(server: String, data: String) async throws {
        // Every step has its own limit; this is for one that hangs where no limit reaches.
        giveUp(after: CommandLine.arguments.contains("--engines") ? 1500 : 300, "this computer")
        watchForFreezes("this-computer")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        try check("the app has a data folder of its own", !data.isEmpty)
        let support = data + "/computer"
        try await ask("manual")

        store.actions.submitServer(server)
        try await wait("signed in through the browser step", 60) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.composer.models.isEmpty
        }
        guard let computer = store.computerActions else { throw Failure(description: "no computer actions") }
        PictureRunner.openSettings?()
        try await wait("Settings is open", 10) { settings != nil }
        store.settingsTab = .computer
        try await computerWait("This Computer says it is not connected", 60) {
            store.computer.phase == .notConnected(existing: nil) && !store.computer.busy
        }
        try await pictureSettings("62-computer-not-connected")

        let before = Set(try await listed("computers").compactMap { $0["id"] as? String })
        computer.connect()
        try await computerWait("connected and online", 45) {
            store.computer.phase == .connected(.running(online: true)) && !store.computer.busy
        }
        let added = try await listed("computers").filter { !before.contains($0["id"] as? String ?? "") }
        try check("the server lists one new computer, online", added.count == 1 && added[0]["online"] as? Bool == true)
        guard let id = added[0]["id"] as? String else { throw Failure(description: "the computer has no id") }
        let running = await galopins(support)
        try check("a galopin of the app's runs", !running.isEmpty)
        try await pictureSettings("63-computer-connected")
        if CommandLine.arguments.contains("--engines") { return try await engines(computer) }

        // Beside the app's data, not inside it, and with no symbolic link in the way.
        let shared = URL(fileURLWithPath: data).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("cerea-e2e-shared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shared) }
        let word = "quince" + UUID().uuidString.prefix(8).lowercased()
        let file = shared.appendingPathComponent("word.txt")
        let contents = "The word is \(word).\n"
        try Data(contents.utf8).write(to: file)
        computer.addFolder(shared.path, write: false)
        try await computerWait("the folder is shared read only, and shared folders are on") {
            store.computer.folders.count == 1 && !store.computer.folders[0].write && !store.computer.folders[0].missing
                && URL(fileURLWithPath: store.computer.folders[0].path).resolvingSymlinksInPath().path
                    == shared.resolvingSymlinksInPath().path
                && store.computer.foldersOn && !store.computer.busy
        }
        let files = try await listed("connectors").filter {
            let place = $0["computer"] as? [String: Any]
            return place?["id"] as? String == id && place?["server"] as? String == "cerea-files"
        }
        try check("on the server the folders switch is on", files.count == 1 && files[0]["enabled"] as? Bool == true)
        try await pictureSettings("64-computer-folder")

        window?.makeKeyAndOrderFront(nil)
        try await ask("echo", ["on": true])
        store.newChat()
        store.actions.selectModel("test-org/test-model")
        // Loaded first: the server doesn't load a computer's connector for a call to one of its tools.
        try await toolTurn("load_tools", ["connectors": ["cerea-files"]], saying: "Use my files",
                           expecting: "read_text_file")
        try await toolTurn("read_text_file", ["path": file.path], saying: "What is the word in my file?",
                           expecting: word, card: "65-computer-approval")
        await pause(1)
        try picture("66-computer-read")
        let asked = try await toolTurn("write_file", ["path": file.path, "content": "changed", "overwrite": true],
                                       saying: "Change the word", expecting: "does not allow changes")
        try check("the write asked first", asked == 1)
        try check("and the file is unchanged", (try? String(contentsOf: file, encoding: .utf8)) == contents)
        await pause(1)
        try picture("67-computer-write-refused")
        try await ask("echo", ["on": false])

        computer.stop()
        try await computerWait("stopped") { store.computer.phase == .connected(.off) && !store.computer.busy }
        try await noGalopin(support, "after Stop")
        try await pictureSettings("68-computer-stopped")
        var offline = false
        for _ in 0..<60 where !offline {
            offline = try await listedComputer(id)?["online"] as? Bool == false
            if !offline { await pause(0.5) }
        }
        try check("the server has it offline", offline)
        computer.start()
        try await computerWait("online again", 45) {
            store.computer.phase == .connected(.running(online: true)) && !store.computer.busy
        }
        let again = try await listedComputer(id)
        try check("the server has it online", again?["online"] as? Bool == true)

        computer.disconnect()
        try await computerWait("disconnected") {
            store.computer.phase == .notConnected(existing: nil) && !store.computer.busy
        }
        try check("with no problem", store.computer.problem == nil)
        let gone = try await listedComputer(id)
        try check("the server no longer lists this computer", gone == nil)
        try await noGalopin(support, "after Disconnect")
        try await pictureSettings("69-computer-disconnected")

        // Connected once more, so that quitting has a galopin to stop. The workflow looks afterwards.
        computer.connect()
        try await computerWait("connected again", 45) {
            store.computer.phase == .connected(.running(online: true)) && !store.computer.busy
        }
        let last = await galopins(support)
        try check("a galopin runs as the app quits", !last.isEmpty)
    }
}

// MARK: Agent sessions

extension Walk {
    private var session: SessionState? { store.agentSession }

    private var sessionBlocks: [BlockState] { session?.transcript.messages.flatMap(\.blocks) ?? [] }

    private func sessionTexts(_ role: MessageState.Role) -> [String] {
        (session?.transcript.messages ?? []).filter { $0.role == role }.map(\.text)
    }

    private var sessionReply: String { sessionTexts(.assistant).joined(separator: "\n") }

    private var openSessionApproval: ApprovalState? {
        sessionBlocks.lazy.compactMap { if case .approval(let a) = $0, a.status == .open { a } else { nil } }.first
    }

    private var agentsNow: String {
        let agents = store.agents
        return [
            "agents: \(agents.phase), notice \(agents.notice?.text ?? "none")",
            "computers \(agents.computers)",
            "sessions \(agents.sessions)",
            "start \(String(describing: agents.start)) \(agents.startProblem ?? "")",
            "turn \(String(describing: session?.turn)), link \(String(describing: session?.link))",
            "queued \(session?.queued ?? [])",
            "last \(String(describing: session?.transcript.messages.suffix(3)))",
        ].joined(separator: ", ")
    }

    /// As `wait`, saying also what became of the agent screens.
    private func agentsWait(_ what: String, _ seconds: Double = 60, _ check: () -> Bool) async throws {
        do {
            try await wait(what, seconds, check)
        } catch {
            throw Failure(description: "\(error); \(agentsNow)")
        }
    }

    /// What the stand-in model answers the coding agent next.
    private func agentAnswer(_ scenario: [String: Any]) async throws {
        try await ask("agentScenario", ["scenario": scenario])
    }

    /// Types in the session's composer and sends.
    private func sendInSession(_ text: String) throws {
        guard let session else { throw Failure(description: "no session on screen") }
        store.drafts[session.draftKey] = text
        store.sendToSession(in: .window)
        try check("the session took the message", store.drafts[session.draftKey].isEmpty)
    }

    /// Computers in the sidebar, a new session, an approval, its changes, a queued message and Stop,
    /// a chat and back, rename and delete.
    func agentSessions(server: String) async throws {
        // Every step has its own limit; this is for one that hangs where no limit reaches.
        giveUp(after: 300, "agents")
        watchForFreezes("agents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)

        let agent = try await ask("agent")
        guard let computer = agent["computerId"] as? String, let workspace = agent["workspaceId"] as? String,
              let project = agent["folder"] as? String else {
            throw Failure(description: "no agent computer: run.mjs needs --agent")
        }

        store.actions.submitServer(server)
        try await wait("signed in through the browser step", 90) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.composer.models.isEmpty
        }
        try await agentsWait("the computer is online, with its folder", 90) {
            store.agents.ready && store.agents.computer(computer)?.status == .online
                && store.agents.computer(computer)?.folders.contains { $0.id == workspace } == true
        }
        store.computersOpen = true
        await pause(1.5)
        try picture("80-computers")

        // As "New Session" on the folder does, then what the sheet does.
        try await agentAnswer(["content": ["The folder holds ", "a README ", "and greet.py."]])
        store.startSession(computer: computer, folder: workspace)
        try await agentsWait("the new-session sheet has its choices", 90) {
            window?.attachedSheet != nil && store.agents.start.map { !$0.loading && !$0.models.isEmpty && !$0.modes.isEmpty } == true
        }
        store.agentsActions?.updateStart { $0.mode = "build" }
        store.startText = "What is in this folder?"
        await pause(1)
        try picture("81-new-session", sheet: true)
        try check("the mode is chosen", store.agents.start?.mode == "build")
        store.agentsActions?.start(store.startText)
        try await agentsWait("the session is open, the sheet closed", 90) {
            session?.transcript.phase == .ready && store.agents.start == nil && window?.attachedSheet == nil
        }
        guard let ref = session?.ref else { throw Failure(description: "no session") }
        try await agentsWait("the first reply ran to the end", 90) {
            session?.turn == .idle && sessionReply.contains("and greet.py.")
        }
        try check("approvals are asked for", session?.permissions == .ask)
        await pause(1)
        try picture("82-session-reply")

        // A file edit that asks.
        let greet = URL(fileURLWithPath: project).appendingPathComponent("greet.py")
        let arguments: [String: Any] = ["path": greet.path, "oldString": "\"Hello, \"", "newString": "\"Good day, \""]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        try await agentAnswer(["toolCalls": [["id": "call_edit", "name": "edit", "arguments": encoded]],
                               "finishReason": "tool_calls", "content": ["I changed ", "the greeting."]])
        try sendInSession("Change the greeting to Good day")
        try await agentsWait("an approval waits for the user") {
            openSessionApproval != nil && session?.turn == .waiting && store.agents.row(ref)?.mark == .needsYou
        }
        try await looks("83-session-approval")
        guard let card = openSessionApproval, let once = card.actions.first(where: { $0.label == "Allow once" }) else {
            throw Failure(description: "no \"Allow once\" on the card: \(String(describing: openSessionApproval))")
        }
        try check("\"Allow once\" stands out", once.role == .primary)
        store.agentsActions?.answer(card.id, action: once.id, values: [:], of: ref)
        try await agentsWait("allowed, and the turn ended", 90) {
            openSessionApproval == nil && session?.turn == .idle && sessionReply.contains("the greeting.")
        }
        try check("the file was edited", (try? String(contentsOf: greet, encoding: .utf8))?.contains("Good day, ") == true)

        store.toggleChanges()
        try await agentsWait("the changes list greet.py with its lines") {
            store.changesShown && store.agentChanges?.phase == .ready
                && store.agentChanges?.files.contains { $0.path == "greet.py" && $0.added == 1 && $0.removed == 1 } == true
        }
        await pause(1.5)
        try picture("84-changes")
        store.toggleChanges()
        try await agentsWait("the panel is closed") { !store.changesShown }

        // A second message while a turn runs, withdrawn; then Stop.
        let words = (0..<100).map { "word-\($0) " }
        try await agentAnswer(["content": words, "chunkDelayMs": 200])
        try sendInSession("Tell me a long story")
        try await agentsWait("the reply is streaming") {
            session?.turn == .running && sessionReply.contains("word-5 ") && store.stoppable
        }
        try sendInSession("Never mind this")
        try await agentsWait("the second message waits") { session?.queued.map(\.text) == ["Never mind this"] }
        try picture("85-working-queued")
        guard let queued = session?.queued.first?.id else { throw Failure(description: "nothing is queued") }
        store.agentsActions?.withdraw(queued, of: ref)
        try await agentsWait("withdrawn") { session?.queued.isEmpty == true }
        store.stopWhatRuns()
        try await agentsWait("stopped") { session?.turn == .idle }
        try check("before its end", !sessionReply.contains("word-99 "))
        try check("the withdrawn message is not there", !sessionTexts(.user).contains("Never mind this"))
        await pause(1)
        try picture("86-stopped")

        // A chat and back.
        let said = sessionTexts(.user)
        store.newChat()
        try await agentsWait("a chat is shown instead") { session == nil && store.selection == nil }
        try await answer(["content": ["A chat reply."], "finishReason": "stop"])
        send("Hello from a chat")
        try await wait("the chat replies") { idle && replyText.contains("A chat reply.") }
        await pause(1)
        try picture("87-chat")
        store.confirmingDelete = store.selection
        try await wait("asked before deleting the chat") { window?.attachedSheet != nil }
        await pause(1)
        try picture("87-delete-chat", sheet: true)
        store.confirmingDelete = nil
        try await wait("the question about the chat is closed") { window?.attachedSheet == nil }
        store.openSession(ref)
        try await agentsWait("back in the session, as it was") {
            session?.ref == ref && session?.transcript.phase == .ready && sessionTexts(.user) == said
        }

        // From the folder to a session, and back the way the user came.
        let folder = AppPage.folder(computer: computer, folder: workspace)
        store.page = .agentsStart
        store.page = folder
        await pause(1)
        try picture("87-folder")
        store.openSession(ref)
        try await agentsWait("the session again") { session?.ref == ref && session?.transcript.phase == .ready }
        await pause(1)
        press(33, "[", .command)
        // The session stays open under the page.
        try await agentsWait("Command-[ goes back to the folder") { store.page == folder }
        press(33, "[", .command)
        try await agentsWait("and to the computers") { store.page == .agentsStart }
        press(30, "]", .command)
        try await agentsWait("Command-] goes forward to the folder") { store.page == folder }
        press(30, "]", .command)
        try await agentsWait("Command-] goes to the session again") {
            store.page == nil && session?.ref == ref && session?.transcript.phase == .ready
        }

        store.startRename(session: ref)
        try check("its row is being renamed", store.renamingSession?.ref == ref)
        await pause(1)
        try picture("88-renaming")
        store.renameSession(ref, to: "Walked session")
        try await agentsWait("renamed") {
            store.agents.row(ref)?.title == "Walked session" && session?.title == "Walked session"
        }

        store.confirmingSessionDelete = ref
        try await agentsWait("asked before deleting") { window?.attachedSheet != nil }
        await pause(1)
        try picture("89-delete-session", sheet: true)
        store.confirmingSessionDelete = nil
        try await agentsWait("the question is closed") { window?.attachedSheet == nil }
        store.deleteSession(ref)
        try await agentsWait("deleted") { session == nil && store.agents.row(ref) == nil }
        try check("with nothing said to have failed", store.agents.notice == nil)
        try check("the folder's files stay", FileManager.default.fileExists(atPath: greet.path))
    }
}

extension Walk {
    /// Opens a short chat and a heavy one in turn, five times each with the page read anew (the first
    /// time just after the app's start), then once with it in memory. One "OPENING" line each; no
    /// time fails the run. The first opening of the heavy chat is sampled, which slows it a little.
    func openings(server: String) async throws {
        // What was printed is in the log also if the run is ended.
        setvbuf(stdout, nil, _IOLBF, 0)
        giveUp(after: 600, "opening")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.regular)
        await pause(2)
        NSApp.activate(ignoringOtherApps: true)
        window?.setFrame(NSRect(x: 0, y: 40, width: 1180, height: 760), display: true)
        window?.makeKeyAndOrderFront(nil)
        let seed = try await ask("opening")
        guard let short = seed["short"] as? String, let heavy = seed["heavy"] as? String else {
            throw Failure(description: "opening: not seeded")
        }
        OpeningClock.shared.watch()
        store.actions.submitServer(server)
        try await wait("signed in through the browser step", 90) {
            store.phase == .signedIn && store.sidebar.phase == .loaded && !store.composer.models.isEmpty
        }
        await pause(3)
        OpeningHooks.keepsNoChats = true
        for round in 1...5 {
            for (name, id) in [("short", short), ("heavy", heavy)] {
                try await opening(name, id, round == 1 ? "cold" : "again \(round)", sampled: round == 1 && name == "heavy")
            }
        }
        OpeningHooks.keepsNoChats = false
        store.select(short)
        await pause(3)
        store.select(heavy)
        await pause(3)
        try await opening("short", short, "memory")
        try await opening("heavy", heavy, "memory")
        try picture("opening")
    }

    /// One click on a chat, followed until the main thread has been idle for a second.
    private func opening(_ name: String, _ id: String, _ kind: String, sampled: Bool = false) async throws {
        if sampled {
            // run.mjs starts `sample` on this process and answers when it runs.
            let file = folder.deletingLastPathComponent().appendingPathComponent("logs/sample.txt").path
            try await ask("sample", ["pid": Int(ProcessInfo.processInfo.processIdentifier), "file": file])
            await pause(0.3)
        }
        let clock = OpeningClock.shared
        clock.begin(chat: id, window: window)
        store.select(id)
        while clock.elapsed < 30_000 {
            await pause(0.05)
            if let drawn = clock.time("drawn"), !store.transcript.loadingEarlier,
               clock.elapsed - max(drawn, clock.lastBusy) >= 1_000 { break }
        }
        let line = clock.end()
        print("OPENING \(name) \(kind)\(sampled ? " (sampled)" : ""): \(line), "
              + "\(store.transcript.messages.count) loaded")
        // What was asked for late is over before the next click.
        await pause(0.5)
    }
}
#endif
