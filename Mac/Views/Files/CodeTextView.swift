import AppKit
import CereaCore
import SwiftUI

/// Source with line numbers and the Mac's find bar (⌘F). A text view of its own, so that long
/// files scroll without delay.
struct CodeTextView: NSViewRepresentable {
    let text: String
    var language = ""
    var wrap = false
    /// Nil: read only. Else told what was typed.
    var edit: ((String) -> Void)? = nil
    /// Told the selected lines (from 1) and their text; nil when nothing is selected.
    var selected: ((CodeSelection?) -> Void)? = nil
    /// Scrolls to this line, from 1; the count makes the same line asked twice scroll twice.
    var goTo: (line: Int, count: Int)? = nil
    /// The text is being written: while it grows, its end stays in view.
    var following = false
    @Environment(\.textScale) private var scale

    final class Holder: NSObject, NSTextViewDelegate {
        var shown: String? = nil
        var language = ""
        var scale: CGFloat = 0
        var wrap: Bool? = nil
        var edit: ((String) -> Void)? = nil
        var selected: ((CodeSelection?) -> Void)? = nil
        var went = 0

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let now = view.string
            shown = now
            if let ruler = view.enclosingScrollView?.verticalRulerView as? LineNumbers { ruler.reset(size: (12 * scale).rounded()) }
            // Very long files keep the colours they have.
            if now.utf16.count <= 100_000, !view.hasMarkedText(), let storage = view.textStorage {
                CodeTextView.colour(storage, language: language)
            }
            edit?(now)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let selected, let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            let value: CodeSelection?
            if range.length == 0 {
                value = nil
            } else {
                let string = view.string as NSString
                let lines = string.lineRange(for: range)
                let from = string.substring(to: lines.location).utf16.filter { $0 == 10 }.count + 1
                var picked = string.substring(with: lines)
                if picked.hasSuffix("\n") { picked.removeLast() }
                let to = from + picked.utf16.filter { $0 == 10 }.count
                value = CodeSelection(from: from, to: to, text: picked)
            }
            // Not while the view is being made.
            DispatchQueue.main.async { selected(value) }
        }
    }

    func makeCoordinator() -> Holder { Holder() }

    fileprivate static func colour(_ storage: NSTextStorage, language: String) {
        let text = storage.string
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: Palette.ink, range: whole)
        for span in SyntaxColors.spans(text, language: language) where span.start + span.length <= storage.length {
            let color: NSColor = switch span.kind {
            case .comment: Palette.codeComment
            case .string: Palette.codeString
            case .number: Palette.codeNumber
            case .keyword: Palette.codeKeyword
            case .name: Palette.codeName
            }
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: span.start, length: span.length))
        }
        storage.endEditing()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        // The older text layout: the line numbers ask it where each line is.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let view = FindTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.delegate = context.coordinator
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.isRichText = false
        view.drawsBackground = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.setAccessibilityLabel(L("Source"))
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        scroll.verticalRulerView = LineNumbers(view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, let container = view.textContainer else { return }
        let holder = context.coordinator
        if holder.wrap != wrap {
            holder.wrap = wrap
            scroll.hasHorizontalScroller = !wrap
            view.isHorizontallyResizable = !wrap
            container.widthTracksTextView = wrap
            let width = wrap ? scroll.contentSize.width : CGFloat.greatestFiniteMagnitude
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            if wrap { view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height)) }
        }
        holder.edit = edit
        holder.selected = selected
        view.isEditable = edit != nil
        view.setAccessibilityLabel(edit == nil ? L("Source") : L("Editor"))
        defer { go(view, holder) }
        guard holder.shown != text || holder.language != language || holder.scale != scale else { return }
        let grew = following && (holder.shown.map { !$0.isEmpty && text != $0 && text.hasPrefix($0) } ?? false)
        let new = holder.shown == nil
        holder.shown = text
        holder.language = language
        holder.scale = scale
        let size = (12 * scale).rounded()
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        view.typingAttributes = [.font: font, .foregroundColor: Palette.ink]
        view.insertionPointColor = Palette.ink
        let styled = NSTextStorage(string: text, attributes: [.font: font, .foregroundColor: Palette.ink])
        CodeTextView.colour(styled, language: language)
        view.textStorage?.setAttributedString(styled)
        // What was there before can't be undone into another file.
        view.undoManager?.removeAllActions()
        if let ruler = scroll.verticalRulerView as? LineNumbers { ruler.reset(size: size) }
        // While it is written, the end stays in view.
        if grew {
            view.scrollToEndOfDocument(nil)
        } else if new {
            // A text just put there is read from its start.
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scrollToBeginningOfDocument(nil)
        }
        if grew || new {
            // Lines are read from their start: scrolled to 0, their first letters are under the numbers.
            DispatchQueue.main.async {
                let clip = scroll.contentView
                var from = clip.bounds
                from.origin.x = -scroll.frame.width
                clip.scroll(to: clip.constrainBoundsRect(from).origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
    }

    private func go(_ view: NSTextView, _ holder: Holder) {
        guard let goTo, goTo.count != holder.went else { return }
        holder.went = goTo.count
        let string = view.string as NSString
        var at = 0, line = 1
        while line < goTo.line, at < string.length {
            at = NSMaxRange(string.lineRange(for: NSRange(location: at, length: 0)))
            line += 1
        }
        let range = string.lineRange(for: NSRange(location: min(at, string.length), length: 0))
        view.setSelectedRange(range)
        DispatchQueue.main.async { view.scrollRangeToVisible(range) }
    }
}

/// Lines selected in a `CodeTextView`, from 1.
struct CodeSelection: Equatable {
    var from: Int
    var to: Int
    var text: String
}

/// ⌘F and ⌘G find in the text that has the keyboard, without a menu of the app's for it.
private final class FindTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if isEditable, window?.firstResponder === self, flags == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
            performTextFinderAction(item)
            return true
        }
        guard window?.firstResponder === self, flags.contains(.command), !flags.contains(.option),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        let action: NSTextFinder.Action
        switch key {
        // ⇧⌘F searches the folder's files where there are some.
        case "f" where !flags.contains(.shift): action = .showFindInterface
        case "g": action = flags.contains(.shift) ? .previousMatch : .nextMatch
        default: return super.performKeyEquivalent(with: event)
        }
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
        return true
    }
}

private final class LineNumbers: NSRulerView {
    private weak var text: NSTextView?
    /// UTF-16 offsets where lines start.
    private var starts: [Int] = [0]
    private var size: CGFloat = 11

    init(_ view: NSTextView) {
        text = view
        super.init(scrollView: view.enclosingScrollView, orientation: .verticalRuler)
        clientView = view
        ruleThickness = 34
        // Since macOS 14 a view draws outside itself unless told not to: the ruler's edge ran up over
        // what is above the text.
        clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: view)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func moved() { needsDisplay = true }

    func reset(size: CGFloat) {
        self.size = max(9, size - 1)
        starts = [0]
        var at = 0
        for unit in (text?.string ?? "").utf16 {
            at += 1
            if unit == 10 { starts.append(at) }
        }
        ruleThickness = max(30, CGFloat(String(starts.count).count) * self.size * 0.65 + 14)
        needsDisplay = true
    }

    /// The line that holds this offset, from 0.
    private func line(at offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text, let layout = text.layoutManager, let container = text.textContainer else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: Palette.inkFaint,
        ]
        let visible = text.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let length = text.string.utf16.count
        var index = line(at: characters.location)
        while index < starts.count, starts[index] <= NSMaxRange(characters) {
            let start = starts[index]
            let fragment: NSRect
            if start < length {
                fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
            } else {
                fragment = layout.extraLineFragmentRect
            }
            let y = convert(NSPoint(x: 0, y: fragment.minY + text.textContainerOrigin.y), from: text).y
            let number = String(index + 1) as NSString
            let width = number.size(withAttributes: attributes).width
            number.draw(at: NSPoint(x: ruleThickness - width - 6, y: y + 1), withAttributes: attributes)
            index += 1
        }
    }
}
