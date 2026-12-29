import AppKit
import CereaCore
import PDFKit
import SwiftUI

// MARK: PDF

@MainActor @Observable
private final class PDFState: NSObject, PDFDocumentDelegate {
    @ObservationIgnored weak var view: PDFView?
    var page = 1
    var pages = 0
    var matches = 0
    var match = 0
    var searching = false
    @ObservationIgnored private var found: [PDFSelection] = []
    @ObservationIgnored private var ended: NSObjectProtocol? = nil

    /// Searches a piece at a time, so that a long document does not hold up the window.
    func find(_ words: String) {
        guard let document = view?.document else { return }
        document.cancelFindString()
        found = []
        matches = 0
        match = 0
        view?.highlightedSelections = nil
        searching = words.count >= 2
        guard searching else { return }
        if ended == nil {
            document.delegate = self
            ended = NotificationCenter.default.addObserver(forName: .PDFDocumentDidEndFind, object: document,
                                                           queue: .main) { [weak self] _ in
                self?.onMain { self?.finished() }
            }
        }
        document.beginFindString(words, withOptions: .caseInsensitive)
    }

    nonisolated func didMatchString(_ instance: PDFSelection) {
        onMain { self.add(instance) }
    }

    /// PDFKit does not say on which thread it calls.
    private nonisolated func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
    }

    private func add(_ instance: PDFSelection) {
        found.append(instance)
        matches = found.count
        // The first is shown at once; the rest are highlighted when all are there.
        if found.count == 1 { step(0) }
    }

    private func finished() {
        // The end of a search that was given up for another.
        guard view?.document?.isFinding != true else { return }
        searching = false
        view?.highlightedSelections = found.isEmpty ? nil : found
    }

    func step(_ by: Int) {
        guard !found.isEmpty, let view else { return }
        match = (match + by + found.count) % found.count
        view.setCurrentSelection(found[match], animate: true)
        view.scrollSelectionToVisible(nil)
    }

    func turned() {
        guard let view, let document = view.document, let current = view.currentPage else { return }
        pages = document.pageCount
        page = document.index(for: current) + 1
    }

    func close() {
        view?.document?.cancelFindString()
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = nil
    }
}

struct PDFPane: View {
    let store: MacStore
    let url: URL
    @State private var state = PDFState()
    @State private var words = ""
    @State private var document: PDFDocument? = nil
    @State private var locked = false
    @State private var unreadable = false
    @State private var password = ""
    @State private var wrong = false
    @State private var contents: [PDFEntry] = []
    @State private var contentsShown = false
    @State private var link: ExternalLink? = nil
    @FocusState private var finding: Bool

    var body: some View {
        Group {
            if let document, locked {
                passwordForm(document)
            } else if let document {
                viewer(document)
            } else if unreadable {
                PanelMessage(text: L("This file isn't a readable PDF."), symbol: "doc.questionmark")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(LinkQuestion(link: $link, open: store.actions.openLink))
        .task {
            guard document == nil else { return }
            guard let opened = PDFDocument(url: url) else { return unreadable = true }
            locked = opened.isLocked
            document = opened
            if !locked {
                Self.holdFields(of: opened)
                contents = PDFEntry.list(of: opened)
            }
        }
        .onDisappear { state.close() }
    }

    /// The password stays in this field: it is given to PDFKit and nowhere else.
    private func passwordForm(_ document: PDFDocument) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.doc").textFont(24).foregroundStyle(Color.inkFaint).accessibilityHidden(true)
            Text(L("This PDF is protected by a password.")).textFont(13).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SecureField(L("Password"), text: $password).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                .onSubmit { unlock(document) }
            if wrong {
                Text(L("That password did not open the file. Try again.")).textFont(12).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(L("Open")) { unlock(document) }.disabled(password.isEmpty)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock(_ document: PDFDocument) {
        guard !password.isEmpty else { return }
        wrong = !document.unlock(withPassword: password)
        password = ""
        if !wrong {
            Self.holdFields(of: document)
            contents = PDFEntry.list(of: document)
            locked = false
        }
    }

    /// Reading changes nothing: what is typed into a form would be lost. "Edit" opens the file again.
    private static func holdFields(of document: PDFDocument) {
        for index in 0..<document.pageCount {
            for field in document.page(at: index)?.annotations ?? [] where field.type == "Widget" {
                field.isReadOnly = true
            }
        }
    }

    private func viewer(_ document: PDFDocument) -> some View {
        VStack(spacing: 0) {
            Flow(spacing: 8) {
                if !contents.isEmpty {
                    IconButton(symbol: "list.bullet.indent", label: L("Contents"), size: 12) { contentsShown.toggle() }
                        .popover(isPresented: $contentsShown, arrowEdge: .bottom) { contentsList }
                }
                Text(L("Page \(state.page) of \(state.pages)")).textFont(11).foregroundStyle(Color.inkMuted)
                    .monospacedDigit().fixedSize().frame(height: 24)
                HStack(spacing: 2) {
                    IconButton(symbol: "minus.magnifyingglass", label: L("Zoom Out"), size: 12) { state.view?.zoomOut(nil) }
                    IconButton(symbol: "plus.magnifyingglass", label: L("Zoom In"), size: 12) { state.view?.zoomIn(nil) }
                    IconButton(symbol: "arrow.left.and.right.square", label: L("Fit the Width"), size: 12) {
                        state.view?.autoScales = true
                    }
                }
                HStack(spacing: 4) {
                    TextField(L("Find"), text: $words).textFieldStyle(.roundedBorder).frame(width: 130)
                        .focused($finding)
                        .onExitCommand { words = "" }
                        .onSubmit { state.step(1) }
                        .onChange(of: words) { _, words in state.find(words) }
                    if words.count >= 2 {
                        Text(state.matches == 0 ? (state.searching ? L("Searching…") : L("Not found"))
                             : L("\(state.match + 1) of \(state.matches)"))
                            .textFont(11).foregroundStyle(Color.inkFaint).monospacedDigit().fixedSize()
                        IconButton(symbol: "chevron.up", label: L("Previous Match"), size: 10) { state.step(-1) }
                        IconButton(symbol: "chevron.down", label: L("Next Match"), size: 10) { state.step(1) }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            PDFHolder(document: document, state: state, ask: { $link.ask($0, mail: true) }) { finding = true }
        }
    }

    private var contentsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(contents) { entry in
                    Button {
                        contentsShown = false
                        state.view?.go(to: entry.destination)
                    } label: {
                        Text(verbatim: entry.title).textFont(12).lineLimit(2)
                            .padding(.leading, CGFloat(entry.depth) * 12)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
            .padding(6)
        }
        .frame(width: 280, height: min(360, CGFloat(contents.count) * 26 + 16))
        .accessibilityLabel(L("Contents"))
    }
}

/// A line of a PDF's table of contents.
private struct PDFEntry: Identifiable {
    let id: Int
    let title: String
    let depth: Int
    let destination: PDFDestination

    /// Flat and bounded. Entries that do something other than go to a page are left out.
    static func list(of document: PDFDocument) -> [PDFEntry] {
        var out: [PDFEntry] = []
        var visited = 0
        func walk(_ node: PDFOutline, _ depth: Int) {
            for i in 0..<node.numberOfChildren {
                guard visited < 2000, let child = node.child(at: i) else { return }
                visited += 1
                if let title = child.label, !title.isEmpty, let destination = child.destination {
                    out.append(PDFEntry(id: out.count, title: title, depth: depth, destination: destination))
                }
                if depth < 6 { walk(child, depth + 1) }
            }
        }
        if let root = document.outlineRoot { walk(root, 0) }
        return out
    }
}

/// The links of a shown document, read or edited.
final class PDFLinks: NSObject, PDFViewDelegate {
    var ask: @MainActor (URL) -> Void = { _ in }
    var observer: NSObjectProtocol?

    /// A link of a document goes nowhere but to a browser or mail app, and only after the user
    /// has seen its address.
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        MainActor.assumeIsolated { ask(url) }
    }
}

private struct PDFHolder: NSViewRepresentable {
    let document: PDFDocument
    let state: PDFState
    /// A link of the document was clicked.
    let ask: @MainActor (URL) -> Void
    /// ⌘F while the keyboard is in the pages.
    let find: () -> Void

    /// ⌘F is the chats' search elsewhere: it is the document's only while the pages have the keyboard.
    private final class PagesView: PDFView {
        var find: () -> Void = {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
               event.charactersIgnoringModifiers == "f",
               (window?.firstResponder as? NSView)?.isDescendant(of: self) == true {
                find()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    func makeCoordinator() -> PDFLinks { PDFLinks() }

    func makeNSView(context: Context) -> PDFView {
        let view = PagesView()
        view.find = find
        context.coordinator.ask = ask
        view.delegate = context.coordinator
        view.displayMode = .singlePageContinuous
        view.document = document
        view.autoScales = true
        state.view = view
        let state = state
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: view, queue: .main) { _ in
            MainActor.assumeIsolated { state.turned() }
        }
        // Not while the view is being made.
        Task { @MainActor in state.turned() }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}

    static func dismantleNSView(_ view: PDFView, coordinator: PDFLinks) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }
}

