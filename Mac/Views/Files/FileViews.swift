import AppKit
import CereaCore
import Quartz
import SwiftUI

/// Draws a fetched file by its kind. Its content is untrusted: web pages and drawings are shown as
/// their source, never run.
struct FileView: View {
    let store: MacStore
    let url: URL
    let name: String
    /// Markdown drawn, or as written.
    var preview = true

    private enum Kind { case pdf, picture, table, markdown, text, quickLook, other }

    private var kind: Kind {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": .pdf
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "tiff", "tif", "avif": .picture
        case "csv", "tsv": .table
        case "md", "markdown": .markdown
        case "txt", "log", "json", "yaml", "yml", "xml", "html", "htm", "svg", "css", "js", "jsx", "ts", "tsx", "py", "swift",
             "sh", "sql", "toml", "ini", "c", "h", "cpp", "java", "go", "rs", "rb", "php", "r", "tex": .text
        case "mp3", "m4a", "wav", "mp4", "mov", "zip": .quickLook
        // Only where the server draws no PDF of it.
        default: OfficePreview.makes(name) ? .quickLook : .other
        }
    }

    var body: some View {
        switch kind {
        case .pdf: PDFPane(store: store, url: url)
        case .picture: PicturePane(url: url, name: name)
        case .table, .markdown, .text: TextFileView(url: url, name: name, table: kind == .table, markdown: kind == .markdown && preview)
        case .quickLook: QuickLookPane(url: url)
        case .other: PanelMessage(text: L("There is no preview for this kind of file."), symbol: "doc.questionmark")
        }
    }
}

private struct TextFileView: View {
    let url: URL
    let name: String
    let table: Bool
    let markdown: Bool
    @State private var text: String? = nil
    @State private var cut = false
    @State private var unreadable = false

    private static let limit = 2_000_000

    var body: some View {
        VStack(spacing: 0) {
            if cut { PanelNote(text: L("Only the start of this file is shown. Save it to see all of it."), symbol: "scissors") }
            if let text {
                if text.isEmpty { PanelMessage(text: L("The file is empty."), symbol: "doc") }
                else if table {
                    TableGrid(csv: text, separator: (name as NSString).pathExtension.lowercased() == "tsv" ? "\t" : ",")
                }
                else if markdown {
                    ScrollView {
                        MarkdownText(text: text).frame(maxWidth: Metrics.column, alignment: .leading)
                            .padding(20).frame(maxWidth: .infinity)
                    }
                } else {
                    CodeTextView(text: text, language: (name as NSString).pathExtension.lowercased())
                }
            } else if unreadable {
                PanelMessage(text: L("This file isn't readable text."), symbol: "doc.questionmark")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            let url = url, limit = Self.limit
            let read = await Task.detached { () -> (String?, Bool) in
                guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, false) }
                defer { try? handle.close() }
                guard var data = try? handle.read(upToCount: limit + 1) else { return ("", false) }
                let cut = data.count > limit
                if cut { data = data.prefix(limit) }
                // A file of bytes, not of words.
                if data.prefix(8000).contains(0) { return (nil, false) }
                return (String(decoding: data, as: UTF8.self), cut)
            }.value
            text = read.0
            cut = read.1
            unreadable = read.0 == nil
        }
    }
}

/// Above the Mac's own preview of an Office file.
struct SimplifiedPreviewNote: View {
    /// Nil where asking the server again would not help.
    var tryAgain: (() -> Void)? = nil

    var body: some View {
        PanelNote(text: L("This preview is simplified and may miss parts of the file."), symbol: "exclamationmark.triangle") {
            if let tryAgain { Button(L("Try Again"), action: tryAgain).controlSize(.small) }
        }
    }
}

// MARK: Pictures

@MainActor
private final class PictureState {
    weak var scroll: FittingScrollView?

    func zoom(_ by: CGFloat) {
        guard let scroll else { return }
        scroll.fitted = false
        scroll.animator().magnification = min(scroll.maxMagnification, max(scroll.minMagnification, scroll.magnification * by))
    }

    func fit() {
        scroll?.fitted = true
        scroll?.fit()
    }
}

/// Shows its picture whole, also when its size changes, until the user zooms.
private final class FittingScrollView: NSScrollView {
    var fitted = true

    /// The whole picture, but not larger than it is.
    func fit() {
        guard let image = documentView, image.frame.width > 0, image.frame.height > 0,
              frame.width > 0, frame.height > 0 else { return }
        magnification = min(1, frame.width / image.frame.width, frame.height / image.frame.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitted { fit() }
    }

    override func magnify(with event: NSEvent) {
        fitted = false
        super.magnify(with: event)
    }
}

private struct PicturePane: View {
    let url: URL
    let name: String
    @State private var state = PictureState()

    var body: some View {
        if let image = NSImage(contentsOf: url), image.size.width > 0 {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    IconButton(symbol: "minus.magnifyingglass", label: L("Zoom Out"), size: 12) { state.zoom(0.75) }
                    IconButton(symbol: "plus.magnifyingglass", label: L("Zoom In"), size: 12) { state.zoom(1.33) }
                    IconButton(symbol: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left",
                               label: L("Fit the Picture"), size: 12) { state.fit() }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                PictureHolder(image: image, name: name, state: state)
            }
        } else {
            PanelMessage(text: L("This picture can't be shown."), symbol: "photo")
        }
    }
}

private struct PictureHolder: NSViewRepresentable {
    let image: NSImage
    let name: String
    let state: PictureState

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FittingScrollView()
        let view = NSImageView(image: image)
        view.frame = NSRect(origin: .zero, size: image.size)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setAccessibilityLabel(name)
        scroll.contentView = CenteringClipView()
        scroll.documentView = view
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 16
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        state.scroll = scroll
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

private final class CenteringClipView: NSClipView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let view = documentView else { return rect }
        if rect.width > view.frame.width { rect.origin.x = (view.frame.width - rect.width) / 2 }
        if rect.height > view.frame.height { rect.origin.y = (view.frame.height - rect.height) / 2 }
        return rect
    }
}

// MARK: Quick Look

private struct QuickLookPane: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else { return container }
        preview.autostarts = false
        preview.previewItem = url as NSURL
        preview.frame = container.bounds
        preview.autoresizingMask = [.width, .height]
        container.addSubview(preview)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        for case let preview as QLPreviewView in view.subviews { preview.close() }
    }
}
