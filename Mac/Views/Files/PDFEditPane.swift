import AppKit
import CereaCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A PDF being edited: the tools, what has to be said, and the pages.
struct PDFEditPane: View {
    let store: MacStore
    let edit: FileEdit
    let marks: PDFMarks
    /// A newer version of the file arrived meanwhile.
    var newer = false
    @State private var tools = PDFToolState()
    @State private var sheet: Sheet? = nil
    @State private var stopAsked = false
    @State private var link: ExternalLink? = nil

    private enum Sheet: Identifiable {
        case comment(PDFSelection?, PDFAnnotation?)
        case describe(PDFAnnotation)
        case signature
        case writing(PDFWriting)

        var id: String {
            switch self {
            case .comment: "comment"
            case .describe: "describe"
            case .signature: "signature"
            case .writing(let writing): writing.id.uuidString
            }
        }
    }

    private var saving: Bool { edit.state == .saving }

    var body: some View {
        VStack(spacing: 0) {
            bar
            options
            notes
            Divider()
            PDFEditPages(marks: marks, tools: tools, locked: saving, ask: { $link.ask($0, mail: true) })
        }
        .modifier(LinkQuestion(link: $link, open: store.actions.openLink))
        .task {
            // Form fields say nothing when they change.
            while !Task.isCancelled {
                edit.look()
                let typing = marks.isTyping()
                if tools.typing != typing { tools.typing = typing }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        .onChange(of: tools.turns) { _, _ in edit.look() }
        .onChange(of: tools.writing?.id) { _, _ in
            if let writing = tools.writing { sheet = .writing(writing) }
        }
        .onChange(of: tools.tool) { _, tool in
            tools.selected = nil
            tools.hint = nil
            if let view = tools.view {
                // Text already chosen when the highlighter is picked up is highlighted.
                if tool == .highlight, let selection = view.currentSelection, !(selection.string ?? "").isEmpty {
                    marks.highlight(selection, color: tools.highlight.color)
                    view.clearSelection()
                }
                for case let layer as PDFEditLayer in view.subviews { view.window?.invalidateCursorRects(for: layer) }
            }
        }
        .sheet(item: $sheet, onDismiss: {
            tools.writing = nil
            // What was just placed can be moved with the arrows.
            if tools.selected != nil { tools.focusPages() }
        }) { which in sheetBody(which) }
        .confirmationDialog(L("This PDF has changes that are not saved. Discard them?"), isPresented: $stopAsked) {
            Button(L("Discard"), role: .destructive) { store.stopFileEdit() }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    // MARK: The tools

    private var bar: some View {
        Flow(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(PDFTool.allCases) { tool in
                    toggle(tool.symbol, tool.label, on: tools.tool == tool) { tools.tool = tool }
                }
                IconButton(symbol: "photo", label: L("Image"), size: 12) { addPicture() }
                IconButton(symbol: "text.bubble", label: L("Comment"), size: 12) { comment() }
                IconButton(symbol: "signature", label: L("Signature"), size: 12) { sheet = .signature }
            }
            HStack(spacing: 2) {
                IconButton(symbol: "arrow.uturn.backward", label: L("Undo"), size: 12) {
                    tools.selected = nil
                    marks.undo()
                }
                .disabled(tools.turns < 0 || !marks.canUndo)
                IconButton(symbol: "arrow.uturn.forward", label: L("Redo"), size: 12) {
                    tools.selected = nil
                    marks.redo()
                }
                .disabled(tools.turns < 0 || !marks.canRedo)
                IconButton(symbol: "trash", label: L("Delete selected"), size: 12) {
                    guard let selected = tools.selected else { return }
                    tools.selected = nil
                    marks.remove(selected)
                }
                .disabled(tools.selected == nil)
                IconButton(symbol: "chevron.backward.circle", label: L("Previous Mark"), size: 12) { tools.step(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                IconButton(symbol: "chevron.forward.circle", label: L("Next Mark"), size: 12) { tools.step(1) }
                    .keyboardShortcut("]", modifiers: [.command, .option])
            }
            HStack(spacing: 6) {
                Button(L("Stop editing")) {
                    marks.commit()
                    if edit.unsaved { stopAsked = true } else { store.stopFileEdit() }
                }
                .controlSize(.small)
                Button(saving ? L("Saving…") : L("Save")) { Task { await edit.save() } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .keyboardShortcut("s", modifiers: .command)
                    // Also while a field is typed in, which counts once it is left.
                    .disabled(!(edit.dirty || tools.typing) || saving)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(saving)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Editing tools"))
    }

    private func toggle(_ symbol: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        IconButton(symbol: symbol, label: label, size: 12, action: action)
            .background(on ? Color.sunken : Color.clear, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Always one line, so that the pages don't move when the tool changes.
    private var options: some View {
        HStack(spacing: 8) {
            switch tools.tool {
            case .highlight:
                swatches(PDFInk.highlight, chosen: tools.highlight) { tools.highlight = $0 }
            case .text:
                swatches(PDFInk.pen, chosen: tools.textInk) { tools.textInk = $0 }
                Picker(L("Text size"), selection: $tools.textSize) {
                    ForEach(PDFInk.textSizes, id: \.self) { size in Text(verbatim: String(Int(size))).tag(size) }
                }
                .controlSize(.small).fixedSize()
            case .draw:
                swatches(PDFInk.pen, chosen: tools.penInk) { tools.penInk = $0 }
                Picker(L("Thickness"), selection: $tools.penWidth) {
                    ForEach(PDFInk.widths, id: \.self) { width in Text(verbatim: String(Int(width))).tag(width) }
                }
                .controlSize(.small).fixedSize()
            case .select:
                if let selected = tools.selected, selected.type == "Stamp" {
                    Button(L("Describe the image")) { sheet = .describe(selected) }.controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            if edit.dirty {
                Text(L("Unsaved changes")).textFont(11).foregroundStyle(Color.inkMuted).lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .disabled(saving)
    }

    private func swatches(_ colours: [PDFInk], chosen: PDFInk, pick: @escaping (PDFInk) -> Void) -> some View {
        HStack(spacing: 4) {
            ForEach(colours) { ink in
                Button {
                    pick(ink)
                } label: {
                    Circle().fill(Color(nsColor: ink.color)).frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.inkFaint, lineWidth: 0.5))
                        .padding(3)
                        .overlay(Circle().strokeBorder(ink == chosen ? Color.ink : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .help(ink.name)
                .accessibilityLabel(ink.name)
                .accessibilityAddTraits(ink == chosen ? .isSelected : [])
            }
        }
    }

    // MARK: What is said

    @ViewBuilder private var notes: some View {
        if let hint = tools.hint {
            PanelNote(text: hint, symbol: "info.circle")
        }
        if newer {
            PanelNote(text: edit.dirty
                      ? L("A newer version of this file arrived. Save to keep your changes as a new version; the other one stays in the list.")
                      : L("A newer version of this file arrived. Stop editing to see it."),
                      symbol: "clock.arrow.circlepath")
        }
        switch edit.saved {
        case .saved(let superseded)?:
            PanelNote(text: superseded ? L("Saved as a new version. The newer version is also kept.") : L("Saved as a new version."),
                      symbol: "checkmark.circle")
        case .unchanged?: PanelNote(text: L("There is nothing new to save."), symbol: "info.circle")
        case nil: EmptyView()
        }
        if case .failed(let problem) = edit.state {
            PanelNote(text: Self.words(problem), symbol: "exclamationmark.triangle") {
                Button(L("Download with my changes")) {
                    guard let data = edit.copy() else { return }
                    store.actions.saveData((edit.target.name as NSString).lastPathComponent, data)
                }
                .controlSize(.small)
            }
        }
    }

    static func words(_ problem: FileEdit.Problem) -> String {
        switch problem {
        case .offline: L("Not saved: the server could not be reached. Your changes are still here; try again.")
        case .signedOut: L("Not saved: you are signed out. Sign in again, then save.")
        case .tooLarge: L("Not saved: the file is too large. Your changes are still here.")
        case .busy: L("Too many PDFs are being saved right now. Wait a moment, then press Save again. Your changes are still here.")
        case .full: L("Not saved: this chat has reached its limit for saved files. Download the file with your changes to keep them.")
        case .baseMissing: L("The version you opened is no longer available, so it cannot be saved over. Download it with your changes to keep them.")
        case .locked: L("Not saved: the assistant is working on this file. Your changes are still here; try again later.")
        case .conflict(let words):
            words.isEmpty ? L("The file changed while it was being saved. Press Save again. Your changes are still here.")
                : L("Not saved: \(words) Your changes are still here.")
        case .other(let words):
            words.isEmpty ? L("Not saved. Your changes are still here; try again.") : L("Not saved: \(words) Your changes are still here.")
        case .unwritable: L("Not saved. Your changes are still here; try again.")
        case .wouldLose: L("Not saved: writing this PDF here would lose parts of it. Download it with your changes, or edit it in another app.")
        }
    }

    // MARK: Comment, picture, signature

    private func comment() {
        if let selection = tools.view?.currentSelection, !(selection.string ?? "").isEmpty {
            sheet = .comment(selection, nil)
        } else if let selected = tools.selected, selected.type != "FreeText" {
            sheet = .comment(nil, selected)
        } else {
            tools.hint = L("Select some text or an item, then press Comment.")
        }
    }

    private func addPicture() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif]
        panel.begin { answer in
            guard answer == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let picture = PDFPictures.read(url) else {
                    tools.hint = L("That picture could not be read. Choose a PNG or JPEG.")
                    return
                }
                place(picture, widest: 200, tallest: 200)
            }
        }
    }

    /// On the page in view, in its middle, where it can be dragged from.
    private func place(_ picture: CGImage, widest: CGFloat, tallest: CGFloat) {
        guard let view = tools.view, let page = view.currentPage, picture.width > 0, picture.height > 0 else { return }
        let paper = page.bounds(for: .cropBox)
        let seen = PageTurn(page.rotation).turned(paper.size)
        let scale = min(min(widest, seen.width / 2) / CGFloat(picture.width),
                        min(tallest, seen.height / 2) / CGFloat(picture.height))
        let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: page)
        tools.tool = .select
        let stamp = marks.stamp(picture, size: CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale),
                                centre: centre, on: page)
        select(stamp)
    }

    /// What was just placed is chosen, and the pages have the keyboard.
    private func select(_ annotation: PDFAnnotation) {
        // After a change of the tool has let go of the selection.
        Task { @MainActor in
            tools.selected = annotation
            tools.focusPages()
        }
    }

    @ViewBuilder private func sheetBody(_ which: Sheet) -> some View {
        switch which {
        case .comment(let selection, let annotation):
            PDFWordsSheet(title: L("Comment"), label: L("Your comment"), initial: annotation?.contents ?? "",
                          confirm: L("Save comment")) { text in
                sheet = nil
                guard let text else { return }
                if let selection {
                    if !text.isEmpty { marks.highlight(selection, color: tools.highlight.color, comment: text) }
                    tools.view?.clearSelection()
                } else if let annotation {
                    marks.reword(annotation, to: text)
                }
            }
        case .describe(let annotation):
            PDFWordsSheet(title: L("Describe the image"), label: L("What the image shows, for screen readers"),
                          initial: annotation.contents ?? "", confirm: L("Save description"), mayBeEmpty: true) { text in
                sheet = nil
                if let text { marks.reword(annotation, to: text) }
            }
        case .writing(let writing):
            PDFWordsSheet(title: L("Text"), label: L("Type your text"), initial: writing.box?.contents ?? "",
                          confirm: L("Add")) { text in
                sheet = nil
                guard let text else { return }
                if let box = writing.box {
                    if text.isEmpty { marks.remove(box) } else { marks.reword(box, to: text) }
                } else if !text.isEmpty {
                    let box = marks.write(text, at: writing.point, on: writing.page, color: tools.textInk.color,
                                          size: tools.textSize)
                    select(box)
                }
            }
        case .signature:
            PDFSignatureSheet { picture in
                sheet = nil
                if let picture { place(picture, widest: 180, tallest: 60) }
            }
        }
    }
}

/// A few words: a comment, a text box, what a picture shows.
struct PDFWordsSheet: View {
    let title: String
    let label: String
    let initial: String
    let confirm: String
    var mayBeEmpty = false
    /// Nil: cancelled.
    let done: (String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).textFont(13, .semibold)
            TextEditor(text: $text).textFont(13).focused($focused).frame(height: 96)
                .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.inkFaint.opacity(0.4)))
                .accessibilityLabel(label)
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(confirm) { done(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!mayBeEmpty && initial.isEmpty && text.allSatisfy(\.isWhitespace))
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            text = initial
            focused = true
        }
    }
}
