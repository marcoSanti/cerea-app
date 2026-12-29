import AppKit
import CereaCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Pictures that go onto a page.
enum PDFPictures {
    /// A picture file, its longest side 2000 pixels at most.
    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2000]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A clear canvas of this size, drawn on by `draw`, with its origin at the bottom left.
    static func make(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage? {
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        return context.makeImage()
    }

    static func typed(_ name: String) -> CGImage? {
        let font = NSFont(name: "Snell Roundhand", size: 96) ?? NSFont.systemFont(ofSize: 96)
        let text = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: NSColor.black])
        let size = text.size()
        return make(width: Int(ceil(size.width)) + 24, height: Int(ceil(size.height)) + 12) { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            text.draw(at: CGPoint(x: 12, y: 6))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// The strokes of a pad, cut to what was drawn. Their points are measured from the top left.
    static func drawn(_ strokes: [[CGPoint]]) -> CGImage? {
        let all = strokes.flatMap { $0 }
        guard let first = all.first else { return nil }
        var box = CGRect(origin: first, size: .zero)
        for point in all { box = box.union(CGRect(origin: point, size: .zero)) }
        box = box.insetBy(dx: -4, dy: -4)
        let scale: CGFloat = 3
        return make(width: Int(ceil(box.width * scale)), height: Int(ceil(box.height * scale))) { context in
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(2 * scale)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes {
                let points = stroke.map { CGPoint(x: ($0.x - box.minX) * scale, y: (box.maxY - $0.y) * scale) }
                guard let start = points.first else { continue }
                context.move(to: start)
                for point in points { context.addLine(to: point) }
                context.strokePath()
            }
        }
    }
}

/// A signature as a picture: typed, drawn or from an image. It is held here only.
struct PDFSignatureSheet: View {
    /// Nil: cancelled.
    let done: (CGImage?) -> Void

    enum Way: Hashable { case type, draw, image }

    @State private var way = Way.type
    @State private var name = ""
    @State private var strokes: [[CGPoint]] = []
    @State private var drawing = false
    @State private var picture: CGImage? = nil
    @State private var unreadable = false

    private var ready: Bool {
        switch way {
        case .type: !name.allSatisfy(\.isWhitespace)
        case .draw: !strokes.isEmpty
        case .image: picture != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Add a signature")).textFont(13, .semibold)
            Text(L("This adds a picture of a signature. It is not a digital signature, and it is not kept for later."))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            Picker(L("Add a signature"), selection: $way) {
                Text(L("Type")).tag(Way.type)
                Text(L("Draw")).tag(Way.draw)
                Text(L("Image")).tag(Way.image)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            switch way {
            case .type:
                TextField(L("Your name"), text: $name).textFieldStyle(.roundedBorder)
                    .font(.custom("Snell Roundhand", size: 22))
                    .onChange(of: name) { _, value in if value.count > 60 { name = String(value.prefix(60)) } }
            case .draw:
                pad
                Button(L("Clear")) { strokes = [] }.controlSize(.small)
            case .image:
                Button(L("Choose a Picture…"), action: choose)
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFit().frame(maxHeight: 96)
                        .background(Color.white)
                }
                if unreadable {
                    Text(L("That picture could not be read. Choose a PNG or JPEG.")).textFont(12).foregroundStyle(Color.danger)
                }
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(L("Add signature"), action: add).keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private var pad: some View {
        Canvas { context, _ in
            for stroke in strokes {
                var path = Path()
                path.addLines(stroke)
                context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: 130)
        .background(Color.white, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.inkFaint.opacity(0.4)))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !drawing {
                    drawing = true
                    strokes.append([value.startLocation])
                }
                strokes[strokes.count - 1].append(value.location)
            }
            .onEnded { _ in drawing = false })
        .accessibilityLabel(L("Draw your signature here"))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif]
        panel.begin { answer in
            guard answer == .OK, let url = panel.url else { return }
            Task { @MainActor in
                picture = PDFPictures.read(url)
                unreadable = picture == nil
            }
        }
    }

    private func add() {
        guard ready else { return }
        switch way {
        case .type: done(PDFPictures.typed(name.trimmingCharacters(in: .whitespacesAndNewlines)))
        case .draw: done(PDFPictures.drawn(strokes))
        case .image: done(picture)
        }
    }
}
