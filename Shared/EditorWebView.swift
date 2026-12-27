import AppKit
import CereaCore
import UniformTypeIdentifiers
import WebKit

/// The page of the formatted document editor in a sealed web view (`SealedWebView.seal`): its files
/// come from the app's bundle and the document's pictures through the app, both from the page's own
/// scheme, and nothing else loads. One surface shows one editing session and is then closed.
///
/// The app calls the page with the document as an argument, never as script; what the page says
/// arrives as `EditorPage.Message`.
@MainActor
final class EditorSurface: NSObject, EditorPageHandle, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate,
                           WKScriptMessageHandler {
    /// What the keyboard asks of the view around the page.
    enum Command { case save, find, findNext, findPrevious }

    static let pageURL = URL(string: "\(SealedPolicy.scheme)://page/index.html")!

    /// The built page inside a bundle, where it is.
    static func folder(in bundle: Bundle) -> URL? {
        bundle.url(forResource: "index", withExtension: "html", subdirectory: "Editor")?.deletingLastPathComponent()
    }

    static var canSeal: Bool {
        SealedPolicy.canSeal(webRTCSwitch: SealedWebView.hasWebRTCSwitch, hostList: SealedWebView.hasHostList)
    }

    var message: (@MainActor (EditorPage.Message) -> Void)?
    /// The process that draws the page ended, or the page did not arrive.
    var stopped: (@MainActor () -> Void)?
    var command: (@MainActor (Command) -> Void)?
    /// The bytes of a picture of the document, by its hash.
    var picture: (@MainActor (String) async -> Data?)?
    /// The page's script runs, and can be given a document.
    private(set) var loaded = false
    private(set) var dead = false
    private(set) var webView: WKWebView!

    private let folder: URL
    private let policy = SealedPolicy(kind: .editor)
    private var allowedFirstLoad = false
    /// The editor's words, and whether pictures can be added: said before the first document.
    var labels: [String: Any] = [:]
    var uploads = false
    /// The pictures being fetched: a task WebKit stopped must not be answered.
    private var fetching = Set<ObjectIdentifier>()
    /// A document may have hundreds of pictures: they are asked for a few at a time.
    private static let atOnce = 4
    private var asking = 0
    private var turns: [CheckedContinuation<Void, Never>] = []
    #if DEBUG
    /// For the end-to-end walk, which asks the page about itself.
    static weak var latest: EditorSurface?
    #endif

    private init(folder: URL) { self.folder = folder }

    static func make(folder: URL, frame: NSRect = NSRect(x: 0, y: 0, width: 480, height: 600)) async throws -> EditorSurface {
        guard canSeal else { throw SealedWebView.SetupFailure(description: "this macOS cannot seal a page") }
        let surface = EditorSurface(folder: folder)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(surface, forURLScheme: SealedPolicy.scheme)
        try await SealedWebView.seal(configuration, policy: surface.policy)
        configuration.userContentController.add(surface, name: EditorPage.messageName)
        let view = EditorView(frame: frame, configuration: configuration)
        view.surface = surface
        view.navigationDelegate = surface
        view.uiDelegate = surface
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        surface.webView = view
        return surface
    }

    // MARK: A spare, loaded ahead

    private static var spare: Task<EditorSurface?, Never>?
    private static var expiry: Task<Void, Never>?
    /// A page that was loaded ahead and not used is closed after this.
    private static let unused = Duration.seconds(300)

    /// Loads a page ahead of its use, so that the editor opens with the text there at once.
    static func warm(folder: URL) {
        guard spare == nil, canSeal else { return }
        spare = Task { await started(folder) }
        expiry = Task {
            try? await Task.sleep(for: unused)
            guard !Task.isCancelled, let idle = spare else { return }
            spare = nil
            await idle.value?.close()
        }
    }

    /// The page loaded ahead, or a new one; nil where none can be made.
    static func take(folder: URL) async -> EditorSurface? {
        expiry?.cancel()
        let ahead = spare
        spare = nil
        if let surface = await ahead?.value {
            if !surface.dead, surface.folder == folder { return surface }
            surface.close()
        }
        return await started(folder)
    }

    private static func started(_ folder: URL) async -> EditorSurface? {
        guard let surface = try? await make(folder: folder) else { return nil }
        surface.webView.load(URLRequest(url: pageURL))
        return surface
    }

    // MARK: What the app tells the page

    /// Shows a document. `ready` with its number follows.
    func open(doc: Int, markdown: String, readOnly: Bool) {
        send("cerea.open(opening).catch(function () {})",
             ["opening": ["doc": doc, "markdown": markdown, "labels": labels, "readOnly": readOnly, "upload": uploads] as [String: Any]])
    }

    func setReadonly(_ value: Bool) { send("cerea.setReadonly(value)", ["value": value]) }

    func appearance(dark: Bool, colors: [String: String]) {
        send("cerea.appearance(dark, colors)", ["dark": dark, "colors": colors])
    }

    /// Whether the page placed the picture in its text; nil when it did not answer in time.
    func pictureAdded(_ id: Int, reference: String) async -> Bool? {
        await ask("return await cerea.pictureAdded(id, reference)", ["id": id, "reference": reference]) as? Bool
    }

    /// The app places this one itself.
    func pictureElsewhere(_ id: Int) { send("cerea.pictureElsewhere(id)", ["id": id]) }

    func pictureFailed(_ id: Int) { send("cerea.pictureFailed(id)", ["id": id]) }

    /// The keyboard goes to the text.
    func focus() {
        webView?.window?.makeFirstResponder(webView)
        send("cerea.focus()")
    }

    /// What the editor holds now; nil when the page did not answer in time, or its text is too long
    /// (which it also says in a message).
    func flush() async -> (doc: Int, seq: Int, markdown: String)? {
        guard var answer = await ask("return await cerea.flush()") as? [String: Any] else { return nil }
        answer["type"] = "changed"
        guard case .changed(let doc, let seq, let markdown)? = EditorPage.Message(answer) else { return nil }
        return (doc, seq, markdown)
    }

    /// Selects the next place the words stand, or the one before.
    func find(_ words: String, backwards: Bool, done: @escaping @MainActor (Bool) -> Void) {
        guard let webView, !words.isEmpty else { return done(false) }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        webView.find(words, configuration: configuration) { done($0.matchFound) }
    }

    func close() {
        dead = true
        fetching.removeAll()
        for turn in turns { turn.resume() }
        turns = []
        guard let webView else { return }
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
    }

    private func send(_ script: String, _ arguments: [String: Any] = [:]) {
        webView?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    /// The answer of the page, or nil after `limit`.
    private func ask(_ body: String, _ arguments: [String: Any] = [:], within limit: Duration = .seconds(3)) async -> Any? {
        guard let webView else { return nil }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                once.answer(try? result.get())
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.answer(nil)
            }
        }
    }

    /// The first of the two that comes.
    @MainActor private final class Once {
        private var waiting: CheckedContinuation<Any?, Never>?
        init(_ waiting: CheckedContinuation<Any?, Never>) { self.waiting = waiting }
        func answer(_ value: Any?) {
            waiting?.resume(returning: value)
            waiting = nil
        }
    }

    // MARK: What the page says

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == EditorPage.messageName, message.frameInfo.isMainFrame,
              let said = EditorPage.Message(message.body) else { return }
        if case .loaded = said { loaded = true }
        self.message?(said)
    }

    // MARK: Content

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let asset = EditorPage.asset(url) else {
            return urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
        }
        switch asset {
        case .file(let path, let mimeType):
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(path)) else {
                return urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            }
            answer(urlSchemeTask, url, data, mimeType)
        case .picture(let hash):
            let id = ObjectIdentifier(urlSchemeTask)
            fetching.insert(id)
            Task {
                let data = await fetch(hash, for: id)
                guard fetching.remove(id) != nil else { return }
                guard let data, let type = RasterPicture.type(of: data) else {
                    return urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                }
                answer(urlSchemeTask, url, data, type)
            }
        }
    }

    /// The picture's bytes, once it is its turn; nil where WebKit no longer waits for them.
    private func fetch(_ hash: String, for task: ObjectIdentifier) async -> Data? {
        while asking >= Self.atOnce, !dead { await withCheckedContinuation { turns.append($0) } }
        asking += 1
        defer {
            asking -= 1
            if !turns.isEmpty { turns.removeFirst().resume() }
        }
        guard fetching.contains(task) else { return nil }
        return await picture?(hash)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        fetching.remove(ObjectIdentifier(urlSchemeTask))
    }

    private func answer(_ task: WKURLSchemeTask, _ url: URL, _ data: Data, _ mimeType: String) {
        let headers = policy.responseHeaders(mimeType: mimeType, length: data.count)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return task.didFailWithError(URLError(.badServerResponse))
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    // MARK: Refusals

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The one load the app asked for; after it, nothing navigates.
        guard !navigationAction.shouldPerformDownload, !allowedFirstLoad, navigationAction.request.url == Self.pageURL,
              navigationAction.targetFrame?.isMainFrame == true else { return .cancel }
        allowedFirstLoad = true
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { gone() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Only the page's own load: a navigation that was refused is no failure of the page.
        if !loaded { gone() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { gone() }

    private func gone() {
        dead = true
        stopped?()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    /// The editor's "Upload a picture": the one file the page can be given, and only one the user picks.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard uploads else { return nil }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.urls : nil
    }

    /// The keys of the editor and of the app.
    private final class EditorView: WKWebView {
        weak var surface: EditorSurface?

        private var typedIn: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard typedIn, flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased()
            else { return super.performKeyEquivalent(with: event) }
            if flags == .command, key == "s" || key == "f" {
                surface?.command?(key == "s" ? .save : .find)
                return true
            }
            if key == "g", flags == .command || flags == [.command, .shift] {
                surface?.command?(flags.contains(.shift) ? .findPrevious : .findNext)
                return true
            }
            // The editor's own: undo and redo, bold, italic and inline code. The rest is the app's first.
            if ["z", "b", "i", "e"].contains(key), !flags.contains(.option), !flags.contains(.control) {
                return super.performKeyEquivalent(with: event)
            }
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
            return super.performKeyEquivalent(with: event)
        }

        /// No reloading, going back or opening elsewhere from the page's menu.
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            let unwanted = ["Reload", "GoBack", "GoForward", "OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile",
                            "DownloadImage", "OpenImageInNewWindow", "OpenFrameInNewWindow"]
                .map { "WKMenuItemIdentifier" + $0 }
            for item in menu.items where unwanted.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
            super.willOpenMenu(menu, with: event)
        }
    }
}
