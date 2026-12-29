import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// A document in, its text out.
struct ExtractionToolView: View {
    let store: MacStore
    let context: PageContext
    let status: ToolStatus.Extraction

    private var model: ToolRunModel {
        store.resourceView.model(context, "tool.extraction") { ToolRunModel($0, tool: .extraction) }
    }

    private var types: [UTType] {
        if status.pdfOnly == true { return [.pdf] }
        let endings = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "epub",
                       "png", "jpg", "jpeg", "webp"]
        return endings.compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        let model = model
        let mb = String(status.maxBytes / 1_048_576)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ToolIntro(text: L("Turn a document into text. Choose a PDF, an Office file or an image, then copy or save the text."),
                          limits: !status.available ? "" : status.pdfOnly == true
                            ? L("Up to \(mb) MB per file. The document reader set up here reads PDFs only.")
                            : L("Up to \(mb) MB per file: PDF, Word, Excel, PowerPoint, OpenDocument and EPUB files, and PNG, JPEG or WebP images."))
                if status.available {
                    runner(model)
                } else {
                    ToolUnavailable(
                        title: status.reachable ? L("Document extraction is not set up") : L("Document extraction cannot be reached"),
                        detail: status.reachable
                            ? L("No document reader is set up yet, so documents cannot be read.")
                            : L("The document reading service could not be reached just now. Try again in a moment."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func runner(_ model: ToolRunModel) -> some View {
        ToolRunnerView(store: store, model: model, types: types, maxBytes: status.maxBytes,
                       dropWords: L("Drop a document here"), submit: L("Extract Text"),
                       resultTitle: L("Extracted text"), endings: ["md", "txt"], drawable: true,
                       kept: L("Kept until you delete it. Each entry keeps your document and the text read from it.")) {
            options(model)
        } notes: { result in
            if let pages = result.pages {
                let read = String(pages)
                Text(L("Pages read: \(read)"))
            }
            if let reader = result.documentReaderId { Text(L("Reader: \(reader)")) }
            if result.pagesIgnored == true {
                Text(L("This reader cannot read selected pages and returned the whole document as one text, so the page range could not be applied."))
            } else if result.wholeRead == true {
                Text(L("This reader cannot read selected pages, so it read the whole document. The text below is cut to the pages you asked for."))
            }
            if result.readerFallback == true {
                Text(L("The reader you picked was not available to you, so the default reader read this document."))
            }
        }
    }

    private func options(_ model: ToolRunModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            if model.isPDF {
                ResourceFormField(title: L("Pages"),
                                  help: L("PDF only, for example 3 or 2-4, 7. Leave it empty for the whole document. Some readers charge by the page.")) {
                    TextField(L("All pages"), text: $model.pages).textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260).accessibilityLabel(L("Pages"))
                }
            }
            if status.documentReaders.count > 1 {
                ResourceFormField(title: L("Reader")) {
                    Picker(L("Reader"), selection: $model.reader) {
                        Text(L("Default (\(status.defaultDocumentReaderId ?? ""))")).tag("")
                        ForEach(status.documentReaders) { Text(verbatim: $0.id).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
    }
}
