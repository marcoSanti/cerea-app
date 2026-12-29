import AppKit
import CereaCore
import SwiftUI

/// A picture of a page with the user's marks on it, for the message box.
struct PagePicture: Identifiable {
    let id = UUID()
    let image: CGImage
    let fileName: String
    /// Names the picture in the notes, as `"Title" (v2)`.
    let subject: String
    /// Sample screens: it opens with marks on it.
    var sample = false
}

/// What is being marked.
@MainActor @Observable
final class MarkState {
    var marks: ImageMarks
    var tool = ImageMarks.Tool.comment
    var color = ImageMarks.colors[0]
    /// The note whose words are typed.
    var writing: Int? = nil

    init(_ picture: CGImage) {
        marks = ImageMarks(size: CGSize(width: picture.width, height: picture.height))
    }
}

#if DEBUG
extension MarkState {
    func showSample() {
        let w = marks.size.width, h = marks.size.height
        marks.add(.init(tool: .arrow, color: ImageMarks.colors[0],
                        points: [CGPoint(x: w * 0.2, y: h * 0.8), CGPoint(x: w * 0.45, y: h * 0.5)]))
        marks.add(.init(tool: .rect, color: ImageMarks.colors[1],
                        points: [CGPoint(x: w * 0.55, y: h * 0.55), CGPoint(x: w * 0.85, y: h * 0.8)]))
        let note = marks.addNote(from: CGPoint(x: w * 0.3, y: h * 0.2), to: CGPoint(x: w * 0.7, y: h * 0.35))
        marks.write("Make this title smaller.", note: note)
    }
}
#endif

/// Draws the marks over the picture, in its pixels, into a context whose origin is at the top left.
enum MarkDrawing {
    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func shape(_ shape: ImageMarks.Shape, width: CGFloat) {
        guard let start = shape.points.first, let end = shape.points.last else { return }
        let ink = color(shape.color)
        ink.setStroke()
        ink.setFill()
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch shape.tool {
        case .pen:
            if shape.points.count == 1 {
                NSBezierPath(ovalIn: CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width)).fill()
                return
            }
            path.move(to: start)
            for point in shape.points.dropFirst() { path.line(to: point) }
            path.stroke()
        case .rect:
            path.appendRect(ImageMarks.region(start, end))
            path.stroke()
        case .arrow:
            let angle = atan2(end.y - start.y, end.x - start.x), head = width * 3.5
            path.move(to: start)
            // The shaft stops short of the tip.
            path.line(to: CGPoint(x: end.x - cos(angle) * head * 0.6, y: end.y - sin(angle) * head * 0.6))
            path.stroke()
            let tip = NSBezierPath()
            tip.move(to: end)
            tip.line(to: CGPoint(x: end.x - head * cos(angle - .pi / 6), y: end.y - head * sin(angle - .pi / 6)))
            tip.line(to: CGPoint(x: end.x - head * cos(angle + .pi / 6), y: end.y - head * sin(angle + .pi / 6)))
            tip.close()
            tip.fill()
        case .comment: break
        }
    }

    /// A note's region, dashed, and its number. `number` nil: a region that is still being dragged.
    static func note(_ rect: CGRect, number: Int?, in marks: ImageMarks) {
        let width = marks.strokeWidth
        if rect.width > 0 || rect.height > 0 {
            for (ink, line) in [(NSColor.white, max(2.5, width) + max(2, width * 0.7)),
                                (color(ImageMarks.noteColor), max(2.5, width))] {
                let path = NSBezierPath(rect: rect)
                path.setLineDash([width * 2.2, width * 1.6], count: 2, phase: 0)
                path.lineWidth = line
                ink.setStroke()
                path.stroke()
            }
        }
        guard let number else { return }
        let centre = marks.badgeCentre(rect), radius = marks.badgeRadius
        let circle = NSBezierPath(ovalIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        color(ImageMarks.noteColor).setFill()
        circle.fill()
        circle.lineWidth = marks.badgeHalo
        NSColor.white.setStroke()
        circle.stroke()
        let text = NSAttributedString(string: String(number), attributes: [
            .font: NSFont.systemFont(ofSize: (radius * 1.1).rounded(), weight: .semibold), .foregroundColor: NSColor.white])
        let size = text.size()
        text.draw(at: CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2))
    }

    static func all(_ picture: CGImage, _ marks: ImageMarks) {
        NSImage(cgImage: picture, size: marks.size).draw(in: CGRect(origin: .zero, size: marks.size), from: .zero,
                                                         operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        for shape in marks.shapes { self.shape(shape, width: marks.strokeWidth) }
        for (index, note) in marks.notes.enumerated() { self.note(note.rect, number: index + 1, in: marks) }
    }

    /// The picture with its marks, as PNG at its own size.
    static func png(_ picture: CGImage, _ marks: ImageMarks) -> Data? {
        guard let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(picture.height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        all(picture, marks)
        NSGraphicsContext.restoreGraphicsState()
        guard let out = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
    }
}

private struct MarkCanvas: NSViewRepresentable {
    let picture: CGImage
    let state: MarkState

    func makeNSView(context: Context) -> MarkCanvasView { MarkCanvasView(picture: picture, state: state) }

    func updateNSView(_ view: MarkCanvasView, context: Context) {
        // Read here, so that a change draws again.
        _ = state.marks
        view.needsDisplay = true
    }
}

private final class MarkCanvasView: NSView {
    private let picture: CGImage
    private let state: MarkState
    private var drawing: ImageMarks.Shape? = nil
    private var region: (from: CGPoint, to: CGPoint)? = nil

    init(picture: CGImage, state: MarkState) {
        self.picture = picture
        self.state = state
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Mark up the picture"))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Where the picture is, and how many points one of its pixels takes.
    private var fit: (origin: CGPoint, scale: CGFloat) {
        let size = state.marks.size
        let scale = min(min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1)), 1)
        return (CGPoint(x: (bounds.width - size.width * scale) / 2, y: (bounds.height - size.height * scale) / 2), scale)
    }

    private func pixel(_ event: NSEvent) -> CGPoint {
        let at = convert(event.locationInWindow, from: nil), fit = fit
        return state.marks.clamped(CGPoint(x: (at.x - fit.origin.x) / max(fit.scale, 0.001),
                                           y: (at.y - fit.origin.y) / max(fit.scale, 0.001)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let fit = fit
        context.saveGState()
        context.translateBy(x: fit.origin.x, y: fit.origin.y)
        context.scaleBy(x: fit.scale, y: fit.scale)
        MarkDrawing.all(picture, state.marks)
        if let drawing { MarkDrawing.shape(drawing, width: state.marks.strokeWidth) }
        if let region { MarkDrawing.note(ImageMarks.region(region.from, region.to), number: nil, in: state.marks) }
        context.restoreGState()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        let point = pixel(event)
        if let open = state.writing { state.marks.leave(note: open) }
        // A number is pressed with any tool: it shows that note.
        if let hit = state.marks.note(at: point, scale: fit.scale) {
            state.writing = hit
        } else {
            state.writing = nil
            if state.tool == .comment {
                region = (point, point)
            } else {
                drawing = ImageMarks.Shape(tool: state.tool, color: state.color, points: [point])
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = pixel(event)
        if region != nil { region?.to = point }
        if let shape = drawing {
            drawing?.points = shape.tool == .pen ? shape.points + [point] : [shape.points[0], point]
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let region { state.writing = state.marks.addNote(from: region.from, to: region.to) }
        if let drawing { state.marks.add(drawing) }
        region = nil
        drawing = nil
        needsDisplay = true
    }
}

/// The web's "Mark up the picture": comments, arrows, a pen and boxes, then "Add to chat".
struct MarkPictureSheet: View {
    let picture: PagePicture
    /// The PNG and the notes' text; nil when cancelled.
    let done: ((Data, String?)?) -> Void
    @State private var state: MarkState
    @FocusState private var focused: Int?

    init(picture: PagePicture, done: @escaping ((Data, String?)?) -> Void) {
        self.picture = picture
        self.done = done
        let state = MarkState(picture.image)
        #if DEBUG
        if picture.sample { state.showSample() }
        #endif
        _state = State(initialValue: state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            bar
            MarkCanvas(picture: picture.image, state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            if !state.marks.notes.isEmpty { notes }
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(L("Add to chat"), action: add).keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 440, idealHeight: 620)
        .onChange(of: state.writing) { _, writing in focused = writing }
    }

    private var bar: some View {
        Flow(spacing: 10) {
            Text(L("Mark up the picture")).textFont(13, .semibold)
            Picker(L("Tool"), selection: $state.tool) {
                Image(systemName: "text.bubble").accessibilityLabel(L("Comment")).tag(ImageMarks.Tool.comment)
                Image(systemName: "arrow.up.right").accessibilityLabel(L("Arrow")).tag(ImageMarks.Tool.arrow)
                Image(systemName: "pencil").accessibilityLabel(L("Pen")).tag(ImageMarks.Tool.pen)
                Image(systemName: "square").accessibilityLabel(L("Rectangle")).tag(ImageMarks.Tool.rect)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 4) {
                ForEach(ImageMarks.colors, id: \.self) { hex in
                    Button {
                        state.color = hex
                    } label: {
                        Circle().fill(Color(nsColor: MarkDrawing.color(hex))).frame(width: 14, height: 14).padding(3)
                            .overlay(Circle().strokeBorder(state.color == hex ? Color.ink : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Draw in this colour"))
                    .accessibilityValue(MarkDrawing.color(hex).accessibilityName)
                    .accessibilityAddTraits(state.color == hex ? .isSelected : [])
                }
            }
            // Notes have their own colour.
            .disabled(state.tool == .comment)
            .opacity(state.tool == .comment ? 0.4 : 1)
            IconButton(symbol: "arrow.uturn.backward", label: L("Undo drawing"), size: 12) { state.marks.undo() }
                .disabled(!state.marks.canUndo)
            // ⌘Z undoes a drawing only while no note is typed in: there it undoes the text.
            if focused == nil {
                Button(L("Undo drawing")) { state.marks.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    .disabled(!state.marks.canUndo)
            }
            IconButton(symbol: "trash", label: L("Clear all marks"), size: 12) {
                state.writing = nil
                state.marks.clear()
            }
            .disabled(state.marks.isEmpty)
        }
    }

    private var notes: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(Array(state.marks.notes.enumerated()), id: \.element.id) { index, note in
                    HStack(spacing: 8) {
                        Text(verbatim: String(index + 1)).textFont(11, .semibold).foregroundStyle(Color.white)
                            .frame(width: 18, height: 18)
                            .background(Color(nsColor: MarkDrawing.color(ImageMarks.noteColor)), in: Circle())
                        TextField(L("What about this part?"), text: Binding(
                            get: { note.text }, set: { state.marks.write($0, note: note.id) }), axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(1...4).focused($focused, equals: note.id)
                        IconButton(symbol: "xmark", label: L("Delete note"), size: 10) { state.marks.delete(note: note.id) }
                    }
                }
            }
        }
        .frame(height: min(120, CGFloat(state.marks.notes.count) * 30 + 4))
    }

    private func add() {
        state.marks.finish()
        guard let data = MarkDrawing.png(picture.image, state.marks) else { return done(nil) }
        done((data, state.marks.text(subject: picture.subject)))
    }
}
