import AppKit
import PDFKit

// The tools' colours and kinds, with the web's values.

/// A colour of the tools, with the web's values.
struct PDFInk: Identifiable, Equatable {
    var id: String
    var hex: Int

    var color: NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    var name: String {
        switch id {
        case "yellow": L("Yellow")
        case "green": L("Green")
        case "blue": L("Blue")
        case "pink": L("Pink")
        case "red": L("Red")
        default: L("Black")
        }
    }

    static let highlight = [PDFInk(id: "yellow", hex: 0xFFFF98), PDFInk(id: "green", hex: 0x53FFBC),
                            PDFInk(id: "blue", hex: 0x80EBFF), PDFInk(id: "pink", hex: 0xFFCBE6),
                            PDFInk(id: "red", hex: 0xFF4F5F)]
    static let pen = [PDFInk(id: "black", hex: 0x000000), PDFInk(id: "blue", hex: 0x1C4FD8),
                      PDFInk(id: "red", hex: 0xD11A1A), PDFInk(id: "green", hex: 0x0F7A3D)]
    static let textSizes: [CGFloat] = [10, 12, 16, 24]
    static let widths: [CGFloat] = [1, 3, 6, 12]
}

enum PDFTool: String, CaseIterable, Identifiable {
    case select, highlight, text, draw

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .highlight: "highlighter"
        case .text: "character.textbox"
        case .draw: "pencil.tip"
        }
    }
    var label: String {
        switch self {
        case .select: L("Select and fill in")
        case .highlight: L("Highlight")
        case .text: L("Text")
        case .draw: L("Draw")
        }
    }
}
