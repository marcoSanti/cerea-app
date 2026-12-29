import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// The Markdown of a document with a toolbar, a `/` menu, table editing and pictures. The text stays
/// Markdown, and each command changes only what it names (`MarkdownEditing`).
struct MarkdownEditorView: View {
    let store: MacStore
    @Bindable var editor: DocumentEditor
    let locked: Bool
    @State private var control = MarkdownEditorControl()

    /// Pictures need the calls of a newer server.
    private var pictures: Bool { store.documentCalls && !store.samplePanel }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.disabled(locked)
            if let problem = control.problem {
                PanelNote(text: problem, symbol: "exclamationmark.triangle") {
                    Button(L("Dismiss")) { control.problem = nil }.controlSize(.small)
                }
            }
            if let problem = editor.pictureProblem {
                PanelNote(text: PictureProblem.words(problem), symbol: "exclamationmark.triangle") {
                    Button(L("Dismiss")) { editor.pictureProblem = nil }.controlSize(.small)
                }
            }
            Divider()
            MarkdownSourceView(text: editor.text, control: control, edit: locked ? nil : { editor.text = $0 },
                               picture: pictures ? { editor.insertPicture(file: $0, name: $0.lastPathComponent,
                                                                          temporary: $1) } : nil)
                .overlay(alignment: .topLeading) { slashMenu }
                .clipped()
        }
        // Closed by its own buttons only: a view that goes away must not drop what is typed there.
        .sheet(item: Binding(get: { editor.grid }, set: { _ in })) { grid in
            TableSheet(editor: editor, grid: grid) {
                applyTable(grid)
            } cancel: { editor.closeTable() }
        }
        .onChange(of: editor.arrived.count, initial: true) { insertArrived() }
        .onChange(of: locked) { insertArrived() }
    }

    /// False when the table is not there as it was: the grid stays.
    private func applyTable(_ grid: TableEditing) -> Bool {
        switch grid.outcome(in: editor.text) {
        case .gone: return false
        case .unchanged: break
        // In the text view where it shows this text, so that it can be undone there.
        case .change(let change):
            if control.view?.string != editor.text || !control.apply(change) {
                editor.text = change.applied(to: editor.text)
            }
        }
        editor.closeTable()
        return true
    }

    /// Where the cursor is, once the text can be typed in.
    private func insertArrived() {
        // A turn later: the text view has then been told whether it can be typed in.
        Task { @MainActor in
            guard !locked, !editor.arrived.isEmpty, let view = control.view, view.isEditable else { return }
            guard view.string == editor.text else { return editor.takePictures() }
            for picture in editor.takeArrived() {
                control.run(.picture(alt: picture.alt, reference: picture.reference))
            }
        }
    }

    private var toolbar: some View {
        Flow(spacing: 2) {
            Menu {
                Button(L("Paragraph")) { control.run(.heading(0)) }
                ForEach(1...3, id: \.self) { level in
                    Button(L("Heading \(String(level))")) { control.run(.heading(level)) }
                }
            } label: {
                Image(systemName: "textformat.size").textFont(12)
            }
            .menuStyle(.borderlessButton).fixedSize().frame(height: 24).accessibilityLabel(L("Headings"))
            tool("bold", L("Bold (⌘B)"), .bold)
            tool("italic", L("Italic (⌘I)"), .italic)
            tool("strikethrough", L("Strikethrough"), .strikethrough)
            tool("list.bullet", L("Bulleted List"), .bulletList)
            tool("list.number", L("Numbered List"), .numberedList)
            tool("checklist", L("Checklist"), .taskList)
            tool("text.quote", L("Quote"), .quote)
            tool("chevron.left.forwardslash.chevron.right", L("Code"), .code)
            tool("link", L("Link"), .link)
            if control.table != nil {
                Button(L("Edit Table…")) {
                    if let found = control.table { editor.editTable(found) }
                }
                .controlSize(.small)
            } else {
                tool("tablecells", L("Insert Table"), .table)
            }
            if pictures {
                IconButton(symbol: "photo", label: L("Insert Picture…"), size: 12) { choosePicture() }
                    .disabled(editor.adding > 0)
            }
            Menu {
                Button(L("Code Block")) { control.run(.codeBlock) }
                Button(L("Divider")) { control.run(.divider) }
                Button(L("Inline Equation")) { control.run(.inlineMath) }
                Button(L("Equation Block")) { control.run(.mathBlock) }
                Button(L("Diagram")) { control.run(.diagram) }
            } label: {
                Image(systemName: "plus").textFont(12)
            }
            .menuStyle(.borderlessButton).fixedSize().frame(height: 24).accessibilityLabel(L("Insert"))
            if editor.adding > 0 { ProgressView().controlSize(.small).accessibilityLabel(L("Adding the picture")) }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Formatting"))
    }

    private func tool(_ symbol: String, _ label: String, _ command: MarkdownEditing.Command) -> some View {
        IconButton(symbol: symbol, label: label, size: 12) { control.run(command) }
    }

    @ViewBuilder private var slashMenu: some View {
        if let slash = control.slash, !control.slashItems.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(control.slashItems.enumerated()), id: \.offset) { index, item in
                    Button { control.choose(item) } label: {
                        Label(item.title, systemImage: item.symbol).textFont(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(index == control.slashIndex ? Color.sunken : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(index == control.slashIndex ? .isSelected : [])
                }
            }
            .padding(4)
            .frame(width: 190)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.inkFaint.opacity(0.3)))
            .shadow(radius: 6, y: 2)
            .offset(x: max(8, slash.point.x), y: slash.point.y + 4)
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editor.insertPicture(file: url, name: url.lastPathComponent)
    }
}

/// A line of the `/` menu.
struct SlashItem {
    let title: String
    let symbol: String
    let command: MarkdownEditing.Command

    static var all: [SlashItem] {
        [
            SlashItem(title: L("Heading \(String(1))"), symbol: "textformat.size.larger", command: .heading(1)),
            SlashItem(title: L("Heading \(String(2))"), symbol: "textformat.size", command: .heading(2)),
            SlashItem(title: L("Heading \(String(3))"), symbol: "textformat.size.smaller", command: .heading(3)),
            SlashItem(title: L("Bulleted List"), symbol: "list.bullet", command: .bulletList),
            SlashItem(title: L("Numbered List"), symbol: "list.number", command: .numberedList),
            SlashItem(title: L("Checklist"), symbol: "checklist", command: .taskList),
            SlashItem(title: L("Quote"), symbol: "text.quote", command: .quote),
            SlashItem(title: L("Code Block"), symbol: "chevron.left.forwardslash.chevron.right", command: .codeBlock),
            SlashItem(title: L("Table"), symbol: "tablecells", command: .table),
            SlashItem(title: L("Divider"), symbol: "minus", command: .divider),
            SlashItem(title: L("Equation Block"), symbol: "function", command: .mathBlock),
            SlashItem(title: L("Diagram"), symbol: "point.3.connected.trianglepath.dotted", command: .diagram),
        ]
    }
}

/// What joins the toolbar to the text view.
@MainActor @Observable
final class MarkdownEditorControl {
    struct Slash: Equatable {
        var query: String
        var start: Int
        var caret: Int
        /// Under the cursor, from the text view's top left corner.
        var point: CGPoint
    }

    var slash: Slash? = nil { didSet { if slash?.query != oldValue?.query { slashIndex = 0 } } }
    var slashIndex = 0
    var table: MarkdownTable? = nil
    var problem: String? = nil
    @ObservationIgnored weak var view: NSTextView?
    /// A menu closed with Escape stays closed for that `/`.
    @ObservationIgnored var dismissed: Int? = nil

    var slashItems: [SlashItem] {
        guard let slash else { return [] }
        return slash.query.isEmpty ? SlashItem.all
            : SlashItem.all.filter { $0.title.localizedStandardContains(slash.query) }
    }

    func run(_ command: MarkdownEditing.Command) {
        guard let view else { return }
        let selection = view.selectedRange()
        apply(MarkdownEditing.change(command, in: view.string, location: selection.location, length: selection.length))
    }

    func choose(_ item: SlashItem) {
        guard let slash, let view else { return }
        apply(MarkdownEditing.slash(item.command, in: view.string, start: slash.start, location: slash.caret))
        self.slash = nil
    }

    /// One edit of the text view, so that it can be undone. False when the view did not take it.
    @discardableResult
    func apply(_ change: MarkdownEditing.Change) -> Bool {
        guard let view, view.isEditable else { return false }
        let range = NSRange(location: change.location, length: change.length)
        guard view.shouldChangeText(in: range, replacementString: change.replacement) else { return false }
        view.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: change.replacement,
                                                                                attributes: view.typingAttributes))
        view.didChangeText()
        view.setSelectedRange(NSRange(location: change.selectionLocation, length: change.selectionLength))
        view.scrollRangeToVisible(view.selectedRange())
        view.window?.makeFirstResponder(view)
        return true
    }

    /// Where the cursor stands, for the menu and the table button.
    func look() {
        guard let view else { return }
        let selection = view.selectedRange()
        let text = view.string
        table = text.utf16.count <= 200_000 ? MarkdownTable.at(selection.location, in: text) : nil
        guard view.isEditable, selection.length == 0,
              let found = MarkdownEditing.slashQuery(in: text, location: selection.location), found.start != dismissed,
              let window = view.window, let scroll = view.enclosingScrollView else {
            slash = nil
            return
        }
        let screen = view.firstRect(forCharacterRange: NSRange(location: found.start, length: 0), actualRange: nil)
        let local = scroll.convert(window.convertPoint(fromScreen: screen.origin), from: nil)
        let point = CGPoint(x: local.x, y: scroll.isFlipped ? local.y : scroll.bounds.height - local.y)
        slash = Slash(query: found.query, start: found.start, caret: selection.location, point: point)
    }

    /// The arrows, Return and Escape while the menu is open.
    func take(_ selector: Selector) -> Bool {
        let items = slashItems
        guard slash != nil, !items.isEmpty else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): slashIndex = (slashIndex + 1) % items.count
        case #selector(NSResponder.moveUp(_:)): slashIndex = (slashIndex + items.count - 1) % items.count
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): choose(items[min(slashIndex, items.count - 1)])
        case #selector(NSResponder.cancelOperation(_:)):
            dismissed = slash?.start
            slash = nil
        default: return false
        }
        return true
    }
}

private struct MarkdownSourceView: NSViewRepresentable {
    let text: String
    let control: MarkdownEditorControl
    /// Nil: read only.
    let edit: ((String) -> Void)?
    /// A picture pasted or dropped, and whether the app made its file; nil where none can be added.
    let picture: ((URL, Bool) -> Void)?
    @Environment(\.textScale) private var scale

    final class Holder: NSObject, NSTextViewDelegate {
        var shown: String? = nil
        var scale: CGFloat = 0
        var edit: ((String) -> Void)? = nil
        var control: MarkdownEditorControl? = nil

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let now = view.string
            shown = now
            edit?(now)
            MainActor.assumeIsolated { control?.look() }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            // Not while the view is being made or updated.
            let control = control
            DispatchQueue.main.async { MainActor.assumeIsolated { control?.look() } }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            MainActor.assumeIsolated { control?.take(selector) ?? false }
        }
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = SourceTextView(frame: .zero)
        view.delegate = context.coordinator
        view.allowsUndo = true
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.drawsBackground = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(L("Editor"))
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        control.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? SourceTextView else { return }
        let holder = context.coordinator
        holder.edit = edit
        holder.control = control
        control.view = view
        view.isEditable = edit != nil
        view.control = control
        view.picture = picture
        guard holder.shown != text || holder.scale != scale else { return }
        let other = holder.shown != text
        holder.shown = text
        holder.scale = scale
        let font = NSFont.monospacedSystemFont(ofSize: (13 * scale).rounded(), weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.ink]
        view.typingAttributes = attributes
        view.insertionPointColor = Palette.ink
        let selection = view.selectedRange()
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        // What was there before can't be undone into another text.
        if other { view.undoManager?.removeAllActions() }
        view.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }
}

/// ⌘B, ⌘I, ⌘F and ⌘G while the keyboard is here; pictures pasted and dropped.
private final class SourceTextView: NSTextView {
    var control: MarkdownEditorControl?
    var picture: ((URL, Bool) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard window?.firstResponder === self, flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased()
        else { return super.performKeyEquivalent(with: event) }
        if flags == .command, isEditable, key == "b" || key == "i" {
            MainActor.assumeIsolated { control?.run(key == "b" ? .bold : .italic) }
            return true
        }
        let action: NSTextFinder.Action
        if key == "f" && flags == .command { action = .showFindInterface }
        else if key == "g" && !flags.contains(.option) { action = flags.contains(.shift) ? .previousMatch : .nextMatch }
        else { return super.performKeyEquivalent(with: event) }
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
        return true
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + (picture == nil ? [] : [.fileURL, .png, .tiff])
    }

    override func paste(_ sender: Any?) {
        if !takePicture(.general) { super.paste(sender) }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        takePicture(sender.draggingPasteboard) || super.performDragOperation(sender)
    }

    /// A picture file, or a picture alone on the pasteboard (as a screenshot), goes into the chat.
    private func takePicture(_ pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let picture else { return false }
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
           let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            picture(url, false)
            return true
        }
        // Words come first: a copy from a page holds both.
        guard pasteboard.string(forType: .string) == nil else { return false }
        var data = pasteboard.data(forType: .png)
        if data == nil, let tiff = pasteboard.data(forType: .tiff) {
            data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard let data else { return false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("picture.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url)
        } catch {
            return false
        }
        picture(url, true)
        return true
    }
}
