import AppKit
import CereaCore
import PDFKit

// What the user writes onto a PDF, as PDFKit's own annotations: highlights, text, drawings,
// pictures, comments and the values of form fields. The web interface's editor writes the same kinds
// (pdf.js), so a file marked here opens there and the reverse.

/// A picture or a signature on a page. PDFKit keeps what is drawn here as the annotation's
/// appearance in the saved file.
final class PictureStamp: PDFAnnotation {
    private var picture: CGImage? = nil
    /// How its page is turned on screen: it is drawn upright as seen.
    private var turn = PageTurn(0)

    convenience init(picture: CGImage, bounds: CGRect, turn: PageTurn) {
        self.init(bounds: bounds, forType: .stamp, withProperties: nil)
        self.picture = picture
        self.turn = turn
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let picture else { return super.draw(with: box, in: context) }
        let size = turn.turned(bounds.size)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(turn.degrees) * .pi / 180)
        context.draw(picture, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
    }
}

/// A text box on a turned page, drawn upright as seen.
final class TurnedText: PDFAnnotation {
    private var turn = PageTurn(0)

    convenience init(bounds: CGRect, turn: PageTurn) {
        self.init(bounds: bounds, forType: .freeText, withProperties: nil)
        self.turn = turn
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let size = turn.turned(bounds.size)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(turn.degrees) * .pi / 180)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let words = (contents ?? "") as NSString
        words.draw(with: CGRect(x: -size.width / 2 + 5, y: -size.height / 2 + 4,
                                width: max(size.width - 10, 1), height: max(size.height - 8, 1)),
                   options: [.usesLineFragmentOrigin],
                   attributes: [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: fontColor ?? NSColor.black],
                   context: nil)
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}

/// One thing that was done, so that it can be taken back.
struct PDFStep {
    enum Kind {
        case added([(PDFAnnotation, PDFPage)])
        case removed([(PDFAnnotation, PDFPage)])
        case moved(PDFAnnotation, from: CGRect, to: CGRect)
        /// A comment, or the words of a text box.
        case worded(PDFAnnotation, from: String, to: String)
    }
    var number: Int
    var kind: Kind
}

/// A PDF while it is edited.
@MainActor
final class PDFMarks: FileEditContent {
    let document: PDFDocument
    private var history = EditHistory<PDFStep>()
    private var numbers = 0
    /// Those made here: only these can be moved.
    private var made: [PDFAnnotation] = []
    private var fields: [(key: String, field: PDFAnnotation, before: String)] = []
    /// The pop-up windows of comments that were taken off with their marks.
    private var popups: [ObjectIdentifier: PDFAnnotation] = [:]
    /// Ends what is still typed in a field of the view.
    var endTyping: @MainActor () -> Void = {}
    /// Whether the user is typing in a field of the view.
    var isTyping: @MainActor () -> Bool = { false }
    /// Called after each change, for the view to draw again.
    var redraw: @MainActor () -> Void = {}

    init(_ document: PDFDocument) {
        self.document = document
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for (place, annotation) in page.annotations.enumerated() where annotation.type == "Widget" {
                fields.append(("\(index)/\(place)", annotation, Self.value(annotation)))
            }
        }
    }

    private static func value(_ field: PDFAnnotation) -> String {
        field.widgetFieldType == .button ? "\(field.buttonWidgetState.rawValue)" : field.widgetStringValue ?? ""
    }

    var changes: String {
        var out = "\(history.last?.number ?? 0)"
        for field in fields {
            let now = Self.value(field.field)
            if now != field.before { out += "\u{1}\(field.key)=\(now)" }
        }
        return out
    }

    func commit() { endTyping() }
    func bytes() -> Data? { document.dataRepresentation() }

    /// The whole file is written anew: it is read again, and nothing may be missing.
    func keeps(_ bytes: Data) -> Bool {
        guard let written = PDFDocument(data: bytes) else { return false }
        return Self.counts(document).allKept(in: Self.counts(written))
    }

    private static func form(_ document: PDFDocument) -> CGPDFDictionaryRef? {
        guard let catalog = document.documentRef?.catalog else { return nil }
        var form: CGPDFDictionaryRef? = nil
        return CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form) ? form : nil
    }

    static func counts(_ document: PDFDocument) -> PDFCounts {
        var fields = 0, annotations = 0
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] where annotation.type != "Popup" {
                annotations += 1
                if annotation.type == "Widget" { fields += 1 }
            }
        }
        return PDFCounts(pages: document.pageCount, fields: fields, annotations: annotations,
                         hasForm: form(document) != nil)
    }

    static func isPureXFA(_ document: PDFDocument) -> Bool {
        guard let catalog = document.documentRef?.catalog, let form = form(document) else { return false }
        var xfa: CGPDFObjectRef? = nil
        var rendering: CGPDFBoolean = 0
        var list: CGPDFArrayRef? = nil
        let hasXFA = CGPDFDictionaryGetObject(form, "XFA", &xfa)
        _ = CGPDFDictionaryGetBoolean(catalog, "NeedsRendering", &rendering)
        let fields = CGPDFDictionaryGetArray(form, "Fields", &list) ? list.map { CGPDFArrayGetCount($0) } ?? 0 : 0
        return PDFForm.isPureXFA(hasXFA: hasXFA, needsRendering: rendering != 0, fields: fields)
    }

    private static func turn(_ page: PDFPage?) -> PageTurn { PageTurn(page?.rotation ?? 0) }

    /// The marks as the pages are read.
    var ordered: [PDFAnnotation] {
        var found: [PDFAnnotation] = []
        var places: [MarkOrder.Place] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where Self.isMark(annotation) {
                found.append(annotation)
                places.append(MarkOrder.Place(page: index, rect: annotation.bounds, turn: Self.turn(page)))
            }
        }
        return MarkOrder.sorted(places).map { found[$0] }
    }

    func canMove(_ annotation: PDFAnnotation) -> Bool { isMine(annotation) && annotation.type != "Highlight" }

    /// Moves a mark made here, by points as seen.
    func nudge(_ annotation: PDFAnnotation, right: CGFloat, down: CGFloat) {
        guard canMove(annotation), let page = annotation.page else { return }
        let from = annotation.bounds, delta = Self.turn(page).offset(right: right, down: down)
        annotation.bounds = from.offsetBy(dx: delta.x, dy: delta.y)
        moved(annotation, from: from)
    }

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    func isMine(_ annotation: PDFAnnotation) -> Bool { made.contains { $0 === annotation } }

    /// The marks that can be chosen, commented and deleted: not links, fields or popups.
    static func isMark(_ annotation: PDFAnnotation) -> Bool {
        ["Highlight", "FreeText", "Ink", "Stamp", "Text", "Underline", "StrikeOut", "Square", "Circle", "Line"]
            .contains(annotation.type ?? "")
    }

    private func record(_ kind: PDFStep.Kind) {
        numbers += 1
        history.record(PDFStep(number: numbers, kind: kind))
        redraw()
    }

    /// With the pop-up window of its comment.
    private func putOn(_ annotation: PDFAnnotation, _ page: PDFPage) {
        if !page.annotations.contains(where: { $0 === annotation }) { page.addAnnotation(annotation) }
        if let popup = popups[ObjectIdentifier(annotation)], !page.annotations.contains(where: { $0 === popup }) {
            page.addAnnotation(popup)
        }
    }

    private func takeOff(_ annotation: PDFAnnotation, _ page: PDFPage) {
        if let linked = annotation.popup { popups[ObjectIdentifier(annotation)] = linked as PDFAnnotation }
        page.removeAnnotation(annotation)
        if let popup = popups[ObjectIdentifier(annotation)], page.annotations.contains(where: { $0 === popup }) {
            page.removeAnnotation(popup)
        }
    }

    private func add(_ annotations: [(PDFAnnotation, PDFPage)]) {
        for (annotation, page) in annotations {
            page.addAnnotation(annotation)
            if !isMine(annotation) { made.append(annotation) }
        }
        record(.added(annotations))
    }

    func remove(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        takeOff(annotation, page)
        record(.removed([(annotation, page)]))
    }

    /// Highlights the lines of the selection, one annotation for each page. `comment` is what the
    /// user wrote about them.
    @discardableResult
    func highlight(_ selection: PDFSelection, color: NSColor, comment: String? = nil) -> Bool {
        var lines: [(page: PDFPage, rects: [CGRect])] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let rect = line.bounds(for: page)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                if let at = lines.firstIndex(where: { $0.page === page }) {
                    lines[at].rects.append(rect)
                } else {
                    lines.append((page, [rect]))
                }
            }
        }
        var out: [(PDFAnnotation, PDFPage)] = []
        for (page, rects) in lines {
            let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
            let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            annotation.color = color
            // Each line's corners, measured from the annotation's: top left, top right, bottom left, right.
            var points: [NSValue] = []
            for rect in rects {
                let left = rect.minX - bounds.minX, right = rect.maxX - bounds.minX
                let bottom = rect.minY - bounds.minY, top = rect.maxY - bounds.minY
                for point in [CGPoint(x: left, y: top), CGPoint(x: right, y: top),
                              CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom)] {
                    points.append(NSValue(point: point))
                }
            }
            annotation.quadrilateralPoints = points
            if let comment { annotation.contents = comment }
            out.append((annotation, page))
        }
        guard !out.isEmpty else { return false }
        add(out)
        return true
    }

    func draw(_ points: [CGPoint], on page: PDFPage, color: NSColor, width: CGFloat) {
        guard let first = points.first else { return }
        var box = CGRect(origin: first, size: .zero)
        for point in points { box = box.union(CGRect(origin: point, size: .zero)) }
        box = box.insetBy(dx: -width, dy: -width)
        let annotation = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: first.x - box.minX, y: first.y - box.minY))
        // A click without a drag is a dot.
        for point in points.count > 1 ? Array(points.dropFirst()) : [first] {
            path.line(to: CGPoint(x: point.x - box.minX, y: point.y - box.minY))
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = width
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.color = color
        annotation.add(path)
        add([(annotation, page)])
    }

    private static func box(of text: String, size: CGFloat) -> CGSize {
        let font = NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
        let used = (text as NSString).boundingRect(with: CGSize(width: 400, height: 2000),
                                                   options: [.usesLineFragmentOrigin], attributes: [.font: font])
        return CGSize(width: ceil(used.width) + 10, height: ceil(used.height) + 8)
    }

    /// A text box whose top left, as seen, is at `point`.
    @discardableResult
    func write(_ text: String, at point: CGPoint, on page: PDFPage, color: NSColor, size: CGFloat) -> PDFAnnotation {
        let turn = Self.turn(page)
        let bounds = turn.rect(topLeft: point, visual: Self.box(of: text, size: size))
        let annotation = turn.degrees == 0 ? PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            : TurnedText(bounds: bounds, turn: turn)
        // For editors that lay the words out again.
        if turn.degrees != 0 { annotation.setValue(turn.degrees, forAnnotationKey: PDFAnnotationKey(rawValue: "/Rotate")) }
        annotation.font = NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
        annotation.fontColor = color
        annotation.color = .clear
        annotation.contents = text
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        add([(annotation, page)])
        return annotation
    }

    /// A picture in the middle of `centre`, moved a little when another one is there already.
    func stamp(_ picture: CGImage, size: CGSize, centre: CGPoint, on page: PDFPage) -> PDFAnnotation {
        let paper = page.bounds(for: .cropBox)
        let turn = Self.turn(page), step = turn.offset(right: 18, down: 18), size = turn.turned(size)
        var middle = centre
        for _ in 0..<6 where page.annotations.contains(where: {
            $0.type == "Stamp" && hypot($0.bounds.midX - middle.x, $0.bounds.midY - middle.y) < 16
        }) {
            middle.x += step.x
            middle.y += step.y
        }
        var bounds = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2,
                            width: size.width, height: size.height)
        bounds.origin.x = min(max(bounds.minX, paper.minX), max(paper.maxX - size.width, paper.minX))
        bounds.origin.y = min(max(bounds.minY, paper.minY), max(paper.maxY - size.height, paper.minY))
        let annotation = PictureStamp(picture: picture, bounds: bounds, turn: turn)
        add([(annotation, page)])
        return annotation
    }

    /// The comment of a mark, or the words of a text box.
    func reword(_ annotation: PDFAnnotation, to text: String) {
        let old = annotation.contents ?? ""
        guard old != text else { return }
        set(annotation, words: text)
        record(.worded(annotation, from: old, to: text))
    }

    private func set(_ annotation: PDFAnnotation, words: String) {
        annotation.contents = words
        // A text box is as large as its words; one that was in the file keeps its place.
        if annotation.type == "FreeText", isMine(annotation) {
            let box = Self.box(of: words, size: annotation.font?.pointSize ?? 12)
            let turn = Self.turn(annotation.page)
            annotation.bounds = turn.rect(topLeft: turn.topLeft(of: annotation.bounds), visual: box)
        }
    }

    /// The end of a drag: `from` is where it began.
    func moved(_ annotation: PDFAnnotation, from: CGRect) {
        guard annotation.bounds != from else { return }
        record(.moved(annotation, from: from, to: annotation.bounds))
    }

    func undo() {
        guard let step = history.undo() else { return }
        apply(step.kind, forward: false)
    }

    func redo() {
        guard let step = history.redo() else { return }
        apply(step.kind, forward: true)
    }

    private func apply(_ kind: PDFStep.Kind, forward: Bool) {
        switch kind {
        case .added(let list), .removed(let list):
            let adding: Bool
            if case .added = kind { adding = forward } else { adding = !forward }
            for (annotation, page) in list {
                if adding { putOn(annotation, page) } else { takeOff(annotation, page) }
            }
        case .moved(let annotation, let from, let to): annotation.bounds = forward ? to : from
        case .worded(let annotation, let from, let to): set(annotation, words: forward ? to : from)
        }
        redraw()
    }
}

/// The text that one drag takes, from where it began. What was measured of the pages is kept until it ends.
@MainActor
final class PDFTextDrag {
    private struct Place {
        var page: PDFPage
        var character: Int
        var line: Int
        /// Well above or below any line: on blank paper.
        var blank: Bool
    }

    private struct Page {
        var lines: [PDFSelection]
        var bounds: [CGRect]
        var characters: [Int: (indices: [Int], bounds: [CGRect])] = [:]
    }

    private let document: PDFDocument
    private let page: PDFPage
    private let point: CGPoint
    private var pages: [ObjectIdentifier: Page] = [:]
    private lazy var start = place(point, on: page)

    init(in document: PDFDocument, from page: PDFPage, _ point: CGPoint) {
        self.document = document
        self.page = page
        self.point = point
    }

    /// The text up to a point, also where no character is under it. A page without text ends it at
    /// the nearest text before.
    func selection(to point: CGPoint, on other: PDFPage) -> PDFSelection? {
        let from = document.index(for: page), to = document.index(for: other)
        guard from != NSNotFound, to != NSNotFound else { return nil }
        let end = place(point, on: other)
        if from == to {
            guard let start, let end, !(start.blank && end.blank && start.line == end.line) else { return nil }
            let low = min(start.character, end.character), high = max(start.character, end.character)
            return page.selection(for: NSRange(location: low, length: high - low + 1))
        }
        let (top, bottom) = from < to ? (start, end) : (end, start)
        let all = PDFSelection(document: document)
        for index in min(from, to)...max(from, to) {
            guard let page = document.page(at: index), page.numberOfCharacters > 0 else { continue }
            let low = page === top?.page ? top!.character : 0
            let high = page === bottom?.page ? bottom!.character : page.numberOfCharacters - 1
            if let part = page.selection(for: NSRange(location: low, length: max(high - low + 1, 1))) { all.add(part) }
        }
        return all
    }

    /// PDFKit's own `characterIndex(at:)` and `characterBounds(at:)` do not count the line breaks that
    /// `string` and `selection(for:)` do, so they are off by one more character on every line: only the
    /// selections say where the text is.
    private func place(_ point: CGPoint, on page: PDFPage) -> Place? {
        let turn = PageTurn(page.rotation), id = ObjectIdentifier(page)
        var read = pages[id] ?? {
            let all = page.numberOfCharacters > 0
                ? page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) : nil
            let lines = all?.selectionsByLine() ?? []
            return Page(lines: lines, bounds: lines.map { $0.bounds(for: page) })
        }()
        defer { pages[id] = read }
        guard let line = TextUnderPoint.line(at: point, in: read.bounds, turn: turn) else { return nil }
        let characters = read.characters[line] ?? {
            let text = read.lines[line]
            let indices = (0..<text.numberOfTextRanges(on: page)).flatMap { index -> [Int] in
                let range = text.range(at: index, on: page)
                return range.location == NSNotFound ? [] : Array(range.location..<range.location + range.length)
            }
            return (indices, indices.map {
                page.selection(for: NSRange(location: $0, length: 1))?.bounds(for: page) ?? .zero
            })
        }()
        read.characters[line] = characters
        guard let found = TextUnderPoint.character(at: point, in: characters.bounds, turn: turn) else { return nil }
        return Place(page: page, character: characters.indices[found], line: line,
                     blank: TextUnderPoint.height(of: point, from: read.bounds[line], turn: turn) > 12)
    }
}
