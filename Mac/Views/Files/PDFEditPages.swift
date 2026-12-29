import AppKit
import CereaCore
import PDFKit
import SwiftUI

/// What the tools are set to, and what is chosen on the pages.
@MainActor @Observable
final class PDFToolState {
    var tool = PDFTool.select
    var highlight = PDFInk.highlight[0]
    var textInk = PDFInk.pen[0]
    var textSize: CGFloat = 12
    var penInk = PDFInk.pen[0]
    var penWidth: CGFloat = 3
    var selected: PDFAnnotation? = nil
    /// Counts the changes, so that the bar asks again what can be undone.
    var turns = 0
    /// Where a text box was asked for.
    var writing: PDFWriting? = nil
    var hint: String? = nil
    @ObservationIgnored weak var view: PDFView? = nil
    /// A field of the document is being typed in.
    var typing = false
    /// The pages take the keyboard.
    @ObservationIgnored var focusPages: @MainActor () -> Void = {}
    /// Chooses the next mark, or with -1 the one before.
    @ObservationIgnored var step: @MainActor (Int) -> Void = { _ in }
}

struct PDFWriting: Identifiable {
    let id = UUID()
    var page: PDFPage
    var point: CGPoint
    /// Set when the words of this box are changed.
    var box: PDFAnnotation? = nil
}

/// The pages while they are edited: PDFKit's view, with a layer over it that takes the mouse for the
/// tools that draw. Form fields are PDFKit's own.
struct PDFEditPages: NSViewRepresentable {
    let marks: PDFMarks
    let tools: PDFToolState
    /// While a save is out, nothing changes.
    let locked: Bool
    /// A link of the document was clicked.
    let ask: @MainActor (URL) -> Void

    func makeCoordinator() -> PDFLinks { PDFLinks() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        context.coordinator.ask = ask
        view.delegate = context.coordinator
        view.displayMode = .singlePageContinuous
        view.document = marks.document
        view.autoScales = true
        let layer = PDFEditLayer(marks: marks, tools: tools, pages: view)
        layer.frame = view.bounds
        layer.autoresizingMask = [.width, .height]
        view.addSubview(layer)
        tools.view = view
        tools.focusPages = { [weak layer] in _ = layer?.window?.makeFirstResponder(layer) }
        tools.step = { [weak layer] by in layer?.step(by) }
        marks.isTyping = { [weak view] in
            guard let view, let first = view.window?.firstResponder as? NSView, first !== view,
                  first.isDescendant(of: view) else { return false }
            return first is NSText || first is NSControl || first is NSTextInputClient
        }
        marks.endTyping = { [weak view, weak marks = marks] in
            guard let view, marks?.isTyping() == true else { return }
            view.window?.makeFirstResponder(view)
        }
        marks.redraw = { [weak view, weak layer, weak tools] in
            view?.layoutDocumentView()
            view?.documentView?.needsDisplay = true
            layer?.needsDisplay = true
            tools?.turns += 1
        }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        for case let layer as PDFEditLayer in view.subviews {
            layer.locked = locked
            // Read here, so that a change of them draws the outline anew.
            _ = tools.tool
            _ = tools.selected
            layer.needsDisplay = true
        }
    }
}

final class PDFEditLayer: NSView {
    private let marks: PDFMarks
    private let tools: PDFToolState
    private weak var pages: PDFView?
    var locked = false

    private enum Drag {
        case drawing(PDFPage, [CGPoint])
        case selecting(PDFTextDrag, from: CGPoint)
        case moving(PDFAnnotation, from: CGRect, start: CGPoint, resize: Bool)
    }
    private var drag: Drag? = nil
    private var observers: [NSObjectProtocol] = []
    /// VoiceOver keeps its place only while a mark stays the same element.
    private var elements: [ObjectIdentifier: NSAccessibilityElement] = [:]

    init(marks: PDFMarks, tools: PDFToolState, pages: PDFView) {
        self.marks = marks
        self.tools = tools
        self.pages = pages
        super.init(frame: .zero)
        setAccessibilityLabel(L("Editing the pages"))
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard window != nil, let pages else { return }
        // The outline follows the page when it is scrolled or zoomed.
        var watched: [(NSNotification.Name, Any?)] = [(.PDFViewScaleChanged, pages)]
        if let clip = pages.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            watched.append((NSView.boundsDidChangeNotification, clip))
        }
        for (name, object) in watched {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
    }

    private func place(_ event: NSEvent, on wanted: PDFPage? = nil) -> (page: PDFPage, point: CGPoint)? {
        guard let pages else { return nil }
        let inView = pages.convert(event.locationInWindow, from: nil)
        guard let page = wanted ?? pages.page(for: inView, nearest: false) else { return nil }
        return (page, pages.convert(inView, to: page))
    }

    private func mark(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        page.annotations.reversed().first { PDFMarks.isMark($0) && $0.bounds.insetBy(dx: -3, dy: -3).contains(point) }
    }

    /// With the selection tool only marks are this layer's: text and fields are the page's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let pages, bounds.contains(convert(point, from: superview)) else { return nil }
        if locked || tools.tool != .select { return self }
        if onHandle(convert(point, from: superview)) != nil { return self }
        let inView = pages.convert(point, from: superview)
        guard let page = pages.page(for: inView, nearest: false) else { return nil }
        return mark(at: pages.convert(inView, to: page), on: page) == nil ? nil : self
    }

    /// The corner that resizes a picture, in this view.
    private func handle(of annotation: PDFAnnotation, on page: PDFPage) -> CGPoint {
        guard let pages else { return .zero }
        let corner = PageTurn(page.rotation).bottomRight(of: annotation.bounds)
        return convert(pages.convert(corner, from: page), from: pages)
    }

    /// The chosen picture, when `point` of this view is on its corner.
    private func onHandle(_ point: CGPoint) -> PDFAnnotation? {
        guard let selected = tools.selected, selected is PictureStamp, marks.canMove(selected),
              let page = selected.page else { return nil }
        let corner = handle(of: selected, on: page)
        return hypot(point.x - corner.x, point.y - corner.y) < 10 ? selected : nil
    }

    override func scrollWheel(with event: NSEvent) {
        pages?.documentView?.enclosingScrollView?.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        pages?.magnify(with: event)
    }

    override func resetCursorRects() {
        switch tools.tool {
        case .draw: addCursorRect(bounds, cursor: .crosshair)
        case .text, .highlight: addCursorRect(bounds, cursor: .iBeam)
        case .select: break
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !locked, let at = place(event) else { return }
        window?.makeFirstResponder(self)
        tools.hint = nil
        switch tools.tool {
        case .draw:
            drag = .drawing(at.page, [at.point])
        case .highlight:
            tools.view?.clearSelection()
            guard let document = tools.view?.document else { return }
            drag = .selecting(PDFTextDrag(in: document, from: at.page, at.point), from: event.locationInWindow)
        case .text:
            if let box = mark(at: at.point, on: at.page), box.type == "FreeText" {
                tools.writing = PDFWriting(page: at.page, point: at.point, box: box)
            } else {
                tools.writing = PDFWriting(page: at.page, point: at.point)
            }
        case .select:
            if let picture = onHandle(convert(event.locationInWindow, from: nil)), let page = picture.page,
               let start = place(event, on: page) {
                drag = .moving(picture, from: picture.bounds, start: start.point, resize: true)
                return
            }
            let hit = mark(at: at.point, on: at.page)
            tools.selected = hit
            guard let hit else { return }
            if event.clickCount == 2, hit.type == "FreeText" {
                tools.writing = PDFWriting(page: at.page, point: at.point, box: hit)
            } else if marks.canMove(hit) {
                drag = .moving(hit, from: hit.bounds, start: at.point, resize: false)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        switch drag {
        case .drawing(let page, var points)?:
            guard let at = place(event, on: page) else { return }
            points.append(at.point)
            drag = .drawing(page, points)
        case .selecting(let text, let from)?:
            let to = event.locationInWindow
            // A click with an unsteady hand marks nothing.
            guard tools.view?.currentSelection != nil || hypot(to.x - from.x, to.y - from.y) > 3,
                  let at = place(event) else { return }
            tools.view?.setCurrentSelection(text.selection(to: at.point, on: at.page), animate: false)
        case .moving(let annotation, let from, let start, let resize)?:
            guard let page = annotation.page, let at = place(event, on: page) else { return }
            let dx = at.point.x - start.x, dy = at.point.y - start.y
            if resize {
                // From the bottom right corner as seen, keeping the shape.
                annotation.bounds = PageTurn(page.rotation).resized(from, by: CGPoint(x: dx, y: dy))
            } else {
                annotation.bounds = from.offsetBy(dx: dx, dy: dy)
            }
            pages?.documentView?.needsDisplay = true
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = nil
            needsDisplay = true
        }
        switch drag {
        case .drawing(let page, let points)?:
            marks.draw(points, on: page, color: tools.penInk.color, width: tools.penWidth)
        case .selecting?:
            if let selection = tools.view?.currentSelection, !(selection.string ?? "").isEmpty {
                marks.highlight(selection, color: tools.highlight.color)
            }
            tools.view?.clearSelection()
        case .moving(let annotation, let from, _, _)?:
            marks.moved(annotation, from: from)
        case nil: break
        }
    }

    /// Tab goes through the marks, the arrows move the chosen one (with Shift, further), Delete
    /// takes it off, Return changes the words of a text box, Escape lets go.
    override func keyDown(with event: NSEvent) {
        guard !locked else { return super.keyDown(with: event) }
        if event.keyCode == 48 {
            // Past the last mark the keyboard goes on to what follows.
            if !step(event.modifierFlags.contains(.shift) ? -1 : 1, wrapping: false) { super.keyDown(with: event) }
            return
        }
        guard let selected = tools.selected, let page = selected.page else { return super.keyDown(with: event) }
        let far: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: remove(selected)
        case 53:
            tools.selected = nil
            needsDisplay = true
        case 36 where selected.type == "FreeText":
            tools.writing = PDFWriting(page: page, point: CGPoint(x: selected.bounds.midX, y: selected.bounds.midY),
                                       box: selected)
        case 123 where marks.canMove(selected): marks.nudge(selected, right: -far, down: 0)
        case 124 where marks.canMove(selected): marks.nudge(selected, right: far, down: 0)
        case 125 where marks.canMove(selected): marks.nudge(selected, right: 0, down: far)
        case 126 where marks.canMove(selected): marks.nudge(selected, right: 0, down: -far)
        default: super.keyDown(with: event)
        }
    }

    private func remove(_ annotation: PDFAnnotation) {
        tools.selected = nil
        marks.remove(annotation)
    }

    func step(_ by: Int) {
        guard !locked else { return }
        tools.tool = .select
        window?.makeFirstResponder(self)
        // After the change of the tool has let go of the selection.
        Task { @MainActor [weak self] in _ = self?.step(by, wrapping: true) }
    }

    private func step(_ by: Int, wrapping: Bool) -> Bool {
        let all = marks.ordered
        let current = all.firstIndex { $0 === tools.selected }
        guard let next = MarkOrder.step(all.count, from: current, by: by, wrapping: wrapping) else { return false }
        choose(all[next])
        return true
    }

    private func choose(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        tools.selected = annotation
        pages?.go(to: annotation.bounds.insetBy(dx: -40, dy: -40), on: page)
        needsDisplay = true
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested,
                             userInfo: [.announcement: describe(annotation, on: page),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func describe(_ annotation: PDFAnnotation, on page: PDFPage) -> String {
        let kind = switch annotation.type ?? "" {
        case "Highlight": L("Highlight")
        case "FreeText": L("Text")
        case "Ink": L("Drawing")
        case "Stamp": L("Image")
        default: L("Comment")
        }
        let number = String((pages?.document?.index(for: page) ?? 0) + 1)
        let place = L("\(kind) on page \(number)")
        guard let words = annotation.contents, !words.isEmpty else { return place }
        return place + ": " + words
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityChildren() -> [Any]? {
        guard let pages, let window else { return [] }
        var kept: [ObjectIdentifier: NSAccessibilityElement] = [:]
        let children = marks.ordered.compactMap { annotation -> NSAccessibilityElement? in
            guard let page = annotation.page else { return nil }
            let box = convert(pages.convert(annotation.bounds, from: page), from: pages)
            let element = elements[ObjectIdentifier(annotation)] ?? NSAccessibilityElement()
            kept[ObjectIdentifier(annotation)] = element
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(describe(annotation, on: page))
            element.setAccessibilityParent(self)
            element.setAccessibilityFrame(window.convertToScreen(convert(box, to: nil)))
            var actions = [markAction(L("Choose")) { $0.choose(annotation) }]
            if !locked {
                actions.append(markAction(L("Delete")) { $0.remove(annotation) })
                if marks.canMove(annotation) {
                    actions.append(markAction(L("Move Left")) { $0.marks.nudge(annotation, right: -10, down: 0) })
                    actions.append(markAction(L("Move Right")) { $0.marks.nudge(annotation, right: 10, down: 0) })
                    actions.append(markAction(L("Move Up")) { $0.marks.nudge(annotation, right: 0, down: -10) })
                    actions.append(markAction(L("Move Down")) { $0.marks.nudge(annotation, right: 0, down: 10) })
                }
            }
            element.setAccessibilityCustomActions(actions)
            return element
        }
        elements = kept
        return children
    }

    private func markAction(_ name: String, _ work: @escaping @MainActor (PDFEditLayer) -> Void) -> NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: name) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return false }
                work(self)
                return true
            }
        }
    }

    /// ⌘Z and ⇧⌘Z while the pages have the keyboard; a field being typed in keeps its own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !locked, event.charactersIgnoringModifiers?.lowercased() == "z",
              let pages, let first = window?.firstResponder as? NSView, first.isDescendant(of: pages),
              !(first is NSText) else { return super.performKeyEquivalent(with: event) }
        switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case [.command]: marks.undo()
        case [.command, .shift]: marks.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        tools.selected = nil
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pages else { return }
        if case .drawing(let page, let points)? = drag, let first = points.first {
            let path = NSBezierPath()
            path.move(to: convert(pages.convert(first, from: page), from: pages))
            for point in points { path.line(to: convert(pages.convert(point, from: page), from: pages)) }
            path.lineWidth = tools.penWidth * pages.scaleFactor
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            tools.penInk.color.setStroke()
            path.stroke()
        }
        if let selected = tools.selected, let page = selected.page, page.annotations.contains(where: { $0 === selected }) {
            let box = convert(pages.convert(selected.bounds, from: page), from: pages)
            let outline = NSBezierPath(rect: box.insetBy(dx: -3, dy: -3))
            outline.setLineDash([4, 3], count: 2, phase: 0)
            outline.lineWidth = 1.5
            NSColor.controlAccentColor.setStroke()
            outline.stroke()
            if selected is PictureStamp, marks.canMove(selected) {
                NSColor.controlAccentColor.setFill()
                let corner = handle(of: selected, on: page)
                NSBezierPath(ovalIn: CGRect(x: corner.x - 4, y: corner.y - 4, width: 8, height: 8)).fill()
            }
        }
    }
}
