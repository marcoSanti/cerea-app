import AppKit
import CereaCore
import PDFKit
import SwiftUI

@MainActor extension MacStore {
    /// The logo a deck is drawn and exported with: a file of the chat it names, else the
    /// organisation's. Nil when the deck brings its own or there is none.
    func slideLogo(for content: String) async -> String? {
        let deck = Deck.parse(content)
        if let name = deck.logo {
            if name.hasPrefix("data:") { return nil }
            guard let chat = transcript.chat, let made = transcript.items.file(name),
                  let url = await actions.fetch(made.latest.file(named: made.name, conversation: chat)),
                  let data = try? Data(contentsOf: url), data.count <= 300_000 else { return nil }
            return "data:\(FileKind.mime(of: name));base64," + data.base64EncodedString()
        }
        guard documentCalls, let context = pages else { return nil }
        let client = context.client
        guard case .success(let logo)? = await context.attempt({ try await client.slideLogo() }) else { return nil }
        return logo
    }
}

/// What a document, a table or a deck can be exported as, when the server offers it.
struct ExportMenu: View {
    let store: MacStore
    let artifact: Artifact
    let version: ArtifactVersion
    @State private var job: Task<Void, Never>? = nil
    @State private var simpler: [Int]? = nil

    /// The server finds a document by the number of its version: see `ChatItems.numbersMatch`.
    private var numbered: Bool { store.transcript.items.numbersMatch(artifact.identifier) }
    private var word: Bool { version.type == .markdown && numbered && store.offers("documentWord") }
    private var pdf: Bool { version.type == .markdown && numbered && store.offers("documentPdf") }
    private var sheet: Bool { version.type == .table && store.offers("tableXlsx") }
    private var slidesPDF: Bool { version.type == .slides && store.offers("slidesPdf") }
    private var slidesPPTX: Bool { version.type == .slides && store.offers("slidesPptx") && !isHTMLDeck(version.content) }

    private func name(_ ending: String) -> String {
        let full = artifactFileName(identifier: artifact.identifier, kind: version.type, language: version.language,
                                    content: version.content)
        return (full as NSString).deletingPathExtension + "." + ending
    }

    var body: some View {
        // Earlier messages may hold earlier versions, and parts of this one.
        if store.transcript.items.whole, word || pdf || sheet || slidesPDF || slidesPPTX {
            // What stays while the menu gives way to the progress: its going away cancels.
            HStack(spacing: 0) {
                if job != nil {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small).accessibilityLabel(L("Exporting…"))
                        IconButton(symbol: "xmark.circle", label: L("Cancel Export"), size: 11) {
                            job?.cancel()
                            job = nil
                        }
                    }
                } else {
                    Menu(L("Export")) {
                        if word {
                            Button(L("Word Document…")) { document("docx") }
                            Button(L("Make a Word File in the Chat")) { wordInChat() }
                        }
                        if pdf { Button(L("PDF…")) { document("pdf") } }
                        if sheet { Button(L("Excel Workbook…")) { workbook() } }
                        if slidesPDF {
                            Button(L("PDF…")) { deck(notes: false, print: false) }
                            Button(L("PDF with Notes…")) { deck(notes: true, print: false) }
                            Button(L("Print…")) { deck(notes: false, print: true) }
                            Button(L("Print with Notes…")) { deck(notes: true, print: true) }
                        }
                        if slidesPPTX { Button(L("PowerPoint…")) { checkPowerPoint() } }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.leading, 4)
                }
            }
            .alert(L("Some slides will look simpler"),
                   isPresented: Binding(get: { simpler != nil }, set: { if !$0 { simpler = nil } })) {
                Button(L("Export")) { powerPoint() }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(L("In PowerPoint, these slides are simpler than here: \((simpler ?? []).map(String.init).joined(separator: ", "))."))
            }
            .onDisappear { job?.cancel() }
        }
    }

    /// Runs one export; a failure is said above the window.
    private func run(_ work: @escaping @MainActor (PageContext, CereaClient) async -> Void) {
        guard let context = store.pages else { return }
        job = Task {
            await work(context, context.client)
            if !Task.isCancelled { job = nil }
        }
    }

    private func take<T: Sendable>(_ context: PageContext, _ request: () async throws -> T) async -> T? {
        switch await context.attempt(request) {
        case .success(let value): return value
        case .failure(let problem):
            context.show(.download, problem)
            return nil
        case nil: return nil
        }
    }

    private func document(_ format: String) {
        guard let chat = store.transcript.chat else { return }
        let identifier = artifact.identifier, number = version.number, message = version.countedFrom
        run { context, client in
            guard let data = await take(context, {
                try await client.exportDocument(conversation: chat, identifier: identifier, version: number, format: format,
                                                message: message)
            }) else { return }
            store.actions.saveData(name(format), data)
        }
    }

    private func wordInChat() {
        guard let chat = store.transcript.chat else { return }
        let identifier = artifact.identifier, number = version.number, message = version.countedFrom
        run { context, client in
            guard let file = await take(context, {
                try await client.makeDocumentFile(conversation: chat, identifier: identifier, version: number, message: message)
            }) else { return }
            store.hint = L("“\(file)” was added to the chat.")
            store.actions.reread()
        }
    }

    private func workbook() {
        let content = version.content, title = version.title
        run { context, client in
            guard let data = await take(context, { try await client.tableSpreadsheet(content: content, title: title) }) else { return }
            store.actions.saveData(name("xlsx"), data)
        }
    }

    private func deck(notes: Bool, print: Bool) {
        let content = version.content
        run { context, client in
            let logo = await store.slideLogo(for: content)
            guard let data = await take(context, { try await client.slidesPDF(content: content, logo: logo, notes: notes) })
            else { return }
            if print {
                PDFDocument(data: data)?.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleToFit, autoRotate: true)?.run()
            } else {
                store.actions.saveData(name("pdf"), data)
            }
        }
    }

    private func checkPowerPoint() {
        let content = version.content
        run { context, client in
            guard let custom = await take(context, { try await client.slidesPowerPointCheck(content: content) }) else { return }
            if custom.isEmpty { await writePowerPoint(content, context, client) } else { simpler = custom }
        }
    }

    private func powerPoint() {
        let content = version.content
        run { context, client in await writePowerPoint(content, context, client) }
    }

    private func writePowerPoint(_ content: String, _ context: PageContext, _ client: CereaClient) async {
        guard let answer = await take(context, { try await client.slidesPowerPoint(content: content) }) else { return }
        if answer.dropped > 0 { store.hint = L("\(answer.dropped) parts could not be put into the PowerPoint file.") }
        store.actions.saveData(name("pptx"), answer.0)
    }
}
