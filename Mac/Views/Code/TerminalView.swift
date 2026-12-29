import AppKit
import CereaCore
import SwiftUI

/// A terminal's screen and history, drawn as a grid. It draws what `TerminalScreen` holds and sends
/// keys and pasted text to the connection; nothing the shell prints acts on this Mac.
struct TerminalView: NSViewRepresentable {
    let connection: TerminalConnection
    /// Read so that the view draws again when the screen changes.
    let version: Int
    /// An address on the screen was ⌘-clicked: the app asks before it opens.
    let ask: @MainActor (URL) -> Void
    @Environment(\.textScale) private var textScale

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let grid = TerminalGrid(connection: connection, size: 12 * textScale)
        grid.ask = ask
        grid.autoresizingMask = [.width]
        scroll.documentView = grid
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(grid, selector: #selector(TerminalGrid.roomChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        DispatchQueue.main.async { grid.window?.makeFirstResponder(grid) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? TerminalGrid else { return }
        grid.ask = ask
        grid.use(connection, size: 12 * textScale, version: version)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        if let grid = scroll.documentView { NotificationCenter.default.removeObserver(grid) }
    }
}

final class TerminalGrid: NSView, NSTextInputClient, NSUserInterfaceValidations {
    private var connection: TerminalConnection
    var ask: (@MainActor (URL) -> Void)?
    private var drawn = -1
    private var font: NSFont
    private var cell = CGSize(width: 7, height: 14)
    private var selection: TerminalSelection?
    /// Where the mouse went down; a drag selects from there.
    private var anchor: TerminalSelection?
    /// What an input method is composing.
    private var marked = ""

    init(connection: TerminalConnection, size: CGFloat) {
        self.connection = connection
        font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        measure()
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(L("Terminal"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    private func measure() {
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        cell = CGSize(width: max(width, 1), height: ceil(font.ascender - font.descender + font.leading) + 1)
    }

    func use(_ next: TerminalConnection, size: CGFloat, version: Int) {
        var changed = false
        if next !== connection {
            connection = next
            selection = nil
            anchor = nil
            changed = true
        }
        if font.pointSize != size {
            font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            measure()
            changed = true
        }
        if changed { roomChanged() }
        if changed || version != drawn {
            drawn = version
            layoutLines()
        }
    }

    private let inset: CGFloat = 6

    @objc func roomChanged() {
        guard let room = enclosingScrollView?.contentView.bounds.size, room.width > 40, room.height > 20 else { return }
        connection.resize(columns: Int((room.width - 2 * inset) / cell.width),
                          rows: Int((room.height - 2 * inset) / cell.height))
        layoutLines()
    }

    private var atEnd: Bool {
        guard let clip = enclosingScrollView?.contentView else { return true }
        return clip.bounds.maxY >= frame.height - cell.height
    }

    private func layoutLines() {
        followScreen()
        let follow = atEnd
        let room = enclosingScrollView?.contentView.bounds.height ?? 0
        let height = max(CGFloat(connection.screen.lineCount) * cell.height + 2 * inset, room)
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
        if follow { scrollToEnd() }
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// The selection stays on its text, and goes where the text is gone.
    private func followScreen() {
        if selection?.follow(connection.screen) == false { selection = nil }
        if anchor?.follow(connection.screen) == false { anchor = nil }
    }

    private func scrollToEnd() {
        guard let scroll = enclosingScrollView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(frame.height - scroll.contentView.bounds.height, 0)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Drawing

    private var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    private static let lightNamed: [UInt32] = [
        0x000000, 0xb3261e, 0x1a7f37, 0x8a6100, 0x0b57d0, 0x8b2fa8, 0x0a7285, 0x5f6368,
        0x444746, 0xd93025, 0x188038, 0x9a6700, 0x1967d2, 0x9c36b5, 0x0b7a8f, 0x202124,
    ]
    private static let darkNamed: [UInt32] = [
        0x484f58, 0xff7b72, 0x3fb950, 0xd29922, 0x58a6ff, 0xbc8cff, 0x39c5cf, 0xb1bac4,
        0x6e7681, 0xffa198, 0x56d364, 0xe3b341, 0x79c0ff, 0xd2a8ff, 0x56d4dd, 0xf0f6fc,
    ]

    private func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    private func color(_ color: TerminalScreen.Color, otherwise: NSColor) -> NSColor {
        switch color {
        case .standard: return otherwise
        case .rgb(let r, let g, let b): return rgb(UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b))
        case .indexed(let index):
            let n = Int(index)
            if n < 16 { return rgb((dark ? Self.darkNamed : Self.lightNamed)[n]) }
            if n >= 232 { let v = UInt32(8 + (n - 232) * 10); return rgb(v << 16 | v << 8 | v) }
            let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
            let c = n - 16
            return rgb(steps[c / 36] << 16 | steps[c / 6 % 6] << 8 | steps[c % 6])
        }
    }

    private func colors(_ style: TerminalScreen.Style) -> (text: NSColor, fill: NSColor?) {
        var text = color(style.foreground, otherwise: .textColor)
        var fill: NSColor? = style.background == .standard ? nil : color(style.background, otherwise: .textBackgroundColor)
        if style.attributes.contains(.inverse) {
            (text, fill) = (fill ?? .textBackgroundColor, text)
        }
        if style.attributes.contains(.dim) { text = text.withAlphaComponent(0.6) }
        if style.attributes.contains(.hidden) { text = .clear }
        return (text, fill)
    }

    private func attributes(_ style: TerminalScreen.Style, color: NSColor) -> [NSAttributedString.Key: Any] {
        var used = font
        if style.attributes.contains(.bold) { used = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold) }
        if style.attributes.contains(.italic) { used = NSFontManager.shared.convert(used, toHaveTrait: .italicFontMask) }
        var out: [NSAttributedString.Key: Any] = [.font: used, .foregroundColor: color, .ligature: 0]
        if style.attributes.contains(.underline) { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.attributes.contains(.struck) { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return out
    }

    private func point(column: Int, line: Int) -> NSPoint {
        NSPoint(x: inset + CGFloat(column) * cell.width, y: inset + CGFloat(line) * cell.height)
    }

    override func draw(_ dirty: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirty.fill()
        followScreen()
        let screen = connection.screen
        let first = max(Int((dirty.minY - inset) / cell.height), 0)
        let limit = min(Int((dirty.maxY - inset) / cell.height) + 1, screen.lineCount)
        guard first < limit else { return }
        for index in first..<limit {
            draw(screen.line(index), at: index)
            if let range = selection?.columns(of: index, width: screen.columns) {
                NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
                NSRect(origin: point(column: range.lowerBound, line: index),
                       size: NSSize(width: CGFloat(range.count) * cell.width, height: cell.height)).fill(using: .sourceOver)
            }
        }
        drawCursor(screen)
    }

    private func draw(_ line: TerminalScreen.Line, at index: Int) {
        var column = 0
        let cells = line.cells
        while column < cells.count {
            let style = cells[column].style
            // Plain characters of one style are drawn together; others each in their own cell, so
            // that the grid holds whatever the font does.
            var end = column, text = ""
            while end < cells.count, cells[end].style == style, cells[end].width == 1,
                  cells[end].text.utf8.count == 1 {
                text += cells[end].text
                end += 1
            }
            if end == column {
                text = cells[column].text
                end = column + max(cells[column].width, 1)
            }
            let (ink, fill) = colors(style)
            let origin = point(column: column, line: index)
            if let fill {
                fill.setFill()
                NSRect(origin: origin, size: NSSize(width: CGFloat(end - column) * cell.width, height: cell.height)).fill()
            }
            if !text.allSatisfy({ $0 == " " }) || style.attributes.contains(.underline) {
                (text as NSString).draw(at: origin, withAttributes: attributes(style, color: ink))
            }
            column = end
        }
    }

    private func drawCursor(_ screen: TerminalScreen) {
        let origin = point(column: screen.column, line: screen.historyCount + screen.row)
        let box = NSRect(origin: origin, size: NSSize(width: cell.width, height: cell.height))
        if !marked.isEmpty {
            (marked as NSString).draw(at: origin, withAttributes: [
                .font: font, .foregroundColor: NSColor.textColor, .backgroundColor: NSColor.textBackgroundColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
            return
        }
        guard screen.cursorShown, connection.state == .live else { return }
        NSColor.textColor.withAlphaComponent(0.5).set()
        if window?.firstResponder === self { box.fill(using: .sourceOver) } else { box.frame() }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.contains(.command) else { return super.keyDown(with: event) }
        if marked.isEmpty, let key = Self.key(event) {
            send(TerminalKeys.bytes(key, shift: flags.contains(.shift), option: flags.contains(.option),
                                    control: flags.contains(.control),
                                    applicationCursor: connection.screen.applicationCursor))
        } else if marked.isEmpty, flags.contains(.control),
                  let character = event.charactersIgnoringModifiers?.lowercased().first,
                  let byte = TerminalKeys.control(character) {
            send([byte])
        } else {
            interpretKeyEvents([event])
        }
    }

    private static func key(_ event: NSEvent) -> TerminalKeys.Key? {
        switch event.keyCode {
        case 36, 76: return .enter
        case 48: return .tab
        case 51: return .backspace
        case 53: return .escape
        case 114: return .insert
        case 115: return .home
        case 116: return .pageUp
        case 117: return .delete
        case 119: return .end
        case 121: return .pageDown
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        case 122: return .function(1)
        case 120: return .function(2)
        case 99: return .function(3)
        case 118: return .function(4)
        case 96: return .function(5)
        case 97: return .function(6)
        case 98: return .function(7)
        case 100: return .function(8)
        case 101: return .function(9)
        case 109: return .function(10)
        case 103: return .function(11)
        case 111: return .function(12)
        default: return nil
        }
    }

    private func send(_ bytes: [UInt8]) {
        selection = nil
        anchor = nil
        connection.type(bytes)
        scrollToEnd()
        needsDisplay = true
    }

    // Commands the input system makes of keys are the keys' own business, handled above.
    override func doCommand(by selector: Selector) {}

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !text.isEmpty { send(Array(text.utf8)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        needsDisplay = true
    }

    func unmarkText() { marked = ""; needsDisplay = true }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let screen = connection.screen
        let box = NSRect(origin: point(column: screen.column, line: screen.historyCount + screen.row), size: cell)
        return window?.convertToScreen(convert(box, to: nil)) ?? box
    }

    // MARK: Selection and the pasteboard

    private func place(_ event: NSEvent) -> TerminalSelection.Place {
        let at = convert(event.locationInWindow, from: nil)
        let screen = connection.screen
        let line = min(max(Int((at.y - inset) / cell.height), 0), screen.lineCount - 1)
        let column = min(max(Int((at.x - inset) / cell.width), 0), screen.columns - 1)
        return TerminalSelection.Place(line: line, column: column)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        followScreen()
        let at = place(event)
        let screen = connection.screen
        if event.modifierFlags.contains(.command), let link = screen.link(line: at.line, column: at.column) {
            anchor = nil
            MainActor.assumeIsolated { ask?(link) }
            return
        }
        func made(_ from: Int, _ to: Int) -> TerminalSelection {
            TerminalSelection(from: TerminalSelection.Place(line: at.line, column: from),
                              to: TerminalSelection.Place(line: at.line, column: to), on: screen)
        }
        if event.clickCount == 3 {
            selection = made(0, screen.columns - 1)
        } else if event.clickCount == 2 {
            let cells = screen.line(at.line).cells
            func word(_ i: Int) -> Bool { i >= 0 && i < cells.count && (cells[i].width == 0 || cells[i].text != " ") }
            var from = at.column, to = at.column
            while word(from - 1) { from -= 1 }
            while word(to + 1) { to += 1 }
            selection = made(from, to)
        } else if event.modifierFlags.contains(.shift), var now = selection ?? anchor {
            now.end = at
            selection = now
        } else {
            // A click selects nothing.
            selection = nil
        }
        anchor = made(at.column, at.column)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        followScreen()
        let at = place(event)
        if var now = selection {
            now.end = at
            selection = now
        } else if var from = anchor, from.start != at {
            from.end = at
            selection = from
        }
        autoscroll(with: event)
        needsDisplay = true
    }

    private var selectedText: String {
        followScreen()
        return selection?.text(on: connection.screen) ?? ""
    }

    @objc func copy(_ sender: Any?) {
        let text = selectedText
        if !text.isEmpty { copyToPasteboard(text) }
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        connection.paste(text)
        scrollToEnd()
    }

    override func selectAll(_ sender: Any?) {
        let screen = connection.screen
        selection = TerminalSelection(from: TerminalSelection.Place(line: 0, column: 0),
                                      to: TerminalSelection.Place(line: screen.lineCount - 1, column: screen.columns - 1),
                                      on: screen)
        needsDisplay = true
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return !selectedText.isEmpty }
        if item.action == #selector(paste(_:)) { return NSPasteboard.general.string(forType: .string) != nil }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: L("Copy"), action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: L("Paste"), action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: L("Select All"), action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    // MARK: VoiceOver

    override func accessibilityValue() -> Any? {
        let screen = connection.screen
        return screen.text(from: (screen.historyCount, 0), to: (screen.lineCount - 1, screen.columns - 1))
    }
}
