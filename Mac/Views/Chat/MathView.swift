import CereaCore
import SwiftUI

/// The line that fraction bars sit on, and that a row lines up by.
private enum MathAxisAlignment: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
}

private extension VerticalAlignment {
    static let mathAxis = VerticalAlignment(MathAxisAlignment.self)
}

/// A formula on lines of its own. One the app cannot draw is shown as its source.
struct MathBlockView: View {
    let source: String
    let size: CGFloat
    @Environment(\.textScale) private var scale

    var body: some View {
        if let node = MathParser.parse(source) {
            SidewaysScroll(behind: .page) {
                MathDrawing(node: node, size: ((size + 2) * scale).rounded(), level: 0)
                    .fixedSize()
                    .padding(.vertical, 4)
            }
            .environment(\.layoutDirection, .leftToRight)
            .contextMenu { Button(L("Copy Formula Source")) { copyToPasteboard(source) } }
            .accessibilityElement()
            .accessibilityLabel(L("Formula: \(source)"))
        } else {
            CodeBlockView(language: "", title: L("Formula (source)"), code: source)
        }
    }
}

/// A formula among words, as styled text.
enum MathInline {
    static func attributed(_ formula: MathSpans.Found, size: CGFloat) -> AttributedString {
        guard let runs = MathParser.parse(formula.source).flatMap(MathText.runs) else {
            var out = AttributedString(formula.raw)
            out.font = .system(size: size - 1, design: .monospaced)
            out.backgroundColor = Color.selectedFill
            return out
        }
        var out = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            /// The size at a depth of scripts.
            func points(_ depth: Int) -> CGFloat { depth == 0 ? size : (size * (depth == 1 ? 0.72 : 0.6)).rounded() }
            var font = Font.system(size: points(run.levels.count), design: .serif)
            if run.italic { font = font.italic() }
            if run.bold { font = font.bold() }
            part.font = font
            if let color = run.color.flatMap(mathColor) { part.foregroundColor = color }
            // Each script is moved from the line of the one it stands on.
            if !run.levels.isEmpty {
                part.baselineOffset = run.levels.enumerated().reduce(0) { $0 + points($1.offset) * ($1.element > 0 ? 0.38 : -0.18) }
            }
            out += part
        }
        return out
    }
}

private struct MathDrawing: View {
    let node: MathNode
    let size: CGFloat
    /// How deep in scripts: each step is set smaller.
    let level: Int

    private var font: CGFloat { level == 0 ? size : max(8, (size * (level == 1 ? 0.72 : 0.6)).rounded()) }

    private func draw(_ node: MathNode, deeper: Int = 0) -> AnyView {
        AnyView(MathDrawing(node: node, size: size, level: min(level + deeper, 2)))
    }

    var body: some View {
        switch node {
        case .atom(let text, let style): atom(text, style)
        case .row(let items):
            HStack(alignment: .mathAxis, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    draw(item).padding(.leading, index > 0 && MathText.isName(items[index - 1]) ? font * 0.17 : 0)
                }
            }
        case .fraction(let top, let bottom, let line):
            FractionLayout {
                draw(top)
                draw(bottom)
                Rectangle().opacity(line ? 1 : 0)
            }
            .padding(.horizontal, 1)
        case .root(let index, let body):
            HStack(alignment: .mathAxis, spacing: 0) {
                if let index { draw(index, deeper: 1).offset(x: font * 0.25, y: -font * 0.3) }
                draw(body)
                    .padding(.leading, font * 0.7).padding(.trailing, 2).padding(.top, 3)
                    .overlay { RadicalShape(hook: font * 0.62).stroke(lineWidth: 1) }
            }
        case .scripts(let base, let sub, let sup, let limits):
            ScriptLayout(limits: limits, font: font) {
                draw(base)
                slot(sup)
                slot(sub)
            }
        case .fenced(let open, let body, let close): fenced(open, draw(body), close)
        case .grid(let rows, let open, let close, let align): fenced(open, AnyView(grid(rows, align)), close)
        case .accent(let mark, let body, let under): accent(mark, draw(body), under: under)
        case .space(let ems): Color.clear.frame(width: CGFloat(ems) * font, height: 1)
        case .color(let name, let body):
            if let color = mathColor(name) { draw(body).foregroundStyle(color) } else { draw(body) }
        case .rule: Rectangle().frame(height: 1)
        }
    }

    private func atom(_ text: String, _ style: MathStyle) -> some View {
        let points = style == .large ? font * 1.6 : font
        var shown = Text(verbatim: text).font(.system(size: points, weight: style == .bold ? .bold : .regular, design: .serif))
        if style == .variable { shown = shown.italic() }
        return shown.padding(.horizontal, style == .spaced && level == 0 ? font * 0.24 : style == .large ? 1 : 0)
    }

    private func slot(_ node: MathNode?) -> AnyView {
        node.map { draw($0, deeper: 1) } ?? AnyView(Color.clear.frame(width: 0, height: 0))
    }

    @ViewBuilder private func fenced(_ open: String, _ content: AnyView, _ close: String) -> some View {
        let width = font * 0.42
        content
            .padding(.leading, open.isEmpty ? 0 : width + 1)
            .padding(.trailing, close.isEmpty ? 0 : width + 1)
            .overlay(alignment: .leading) {
                if !open.isEmpty { DelimiterShape(mark: open).stroke(lineWidth: 1).frame(width: width) }
            }
            .overlay(alignment: .trailing) {
                if !close.isEmpty { DelimiterShape(mark: close).stroke(lineWidth: 1).frame(width: width) }
            }
    }

    private func grid(_ rows: [[MathNode]], _ align: MathAlign) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(horizontalSpacing: align == .pairs ? 2 : font, verticalSpacing: font * 0.35) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if row == [.rule] {
                    Rectangle().frame(height: 1).gridCellUnsizedAxes(.horizontal)
                } else {
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        (column < row.count ? draw(row[column]) : AnyView(Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])))
                            .gridColumnAlignment(align == .center ? .center
                                                 : align == .left || column % 2 == 1 ? .leading : .trailing)
                    }
                }
                }
            }
        }
    }

    @ViewBuilder private func accent(_ mark: String, _ content: AnyView, under: Bool) -> some View {
        if mark == MathMark.underbrace || mark == MathMark.overbrace {
            let brace = BraceShape(down: under).stroke(lineWidth: 1).frame(height: max(4, font * 0.35))
            if under {
                content.padding(.bottom, font * 0.45).overlay(alignment: .bottom) { brace }
            } else {
                content.padding(.top, font * 0.45).overlay(alignment: .top) { brace }
            }
        } else if mark == MathMark.box {
            content.padding(.horizontal, 4).padding(.vertical, 2).overlay { Rectangle().stroke(lineWidth: 1) }
        } else if mark == MathMark.cancel {
            content.overlay {
                GeometryReader { room in
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: room.size.height))
                        path.addLine(to: CGPoint(x: room.size.width, y: 0))
                    }
                    .stroke(lineWidth: 1)
                }
            }
        } else if mark == MathMark.phantom {
            content.hidden()
        } else if under {
            content.padding(.bottom, 2).overlay(alignment: .bottom) { Rectangle().frame(height: 1) }
        } else if mark == "\u{0305}" || mark == "\u{0304}" {
            content.padding(.top, 2).overlay(alignment: .top) { Rectangle().frame(height: 1) }
        } else {
            let shown = ["\u{0302}": "^", "\u{20D7}": "→", "\u{20D6}": "←", "\u{20E1}": "↔", "\u{0307}": "˙",
                         "\u{0308}": "¨", "\u{0303}": "~", "\u{0301}": "´", "\u{0300}": "`", "\u{0306}": "˘",
                         "\u{030C}": "ˇ", "\u{030A}": "˚"][mark] ?? mark
            content.padding(.top, font * 0.25).overlay(alignment: .top) {
                Text(verbatim: shown).font(.system(size: font * 0.7, design: .serif)).fixedSize()
                    .offset(y: mark == "\u{20D7}" ? -font * 0.15 : 0)
            }
        }
    }
}

/// Subviews: the top, the bottom and the bar.
private struct FractionLayout: Layout {
    private let gap: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let top = subviews[0].sizeThatFits(.unspecified), bottom = subviews[1].sizeThatFits(.unspecified)
        return CGSize(width: max(top.width, bottom.width) + 6, height: top.height + bottom.height + 2 * gap + 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let top = subviews[0].sizeThatFits(.unspecified)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + top.height + gap), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: 1))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.minY + top.height + 2 * gap + 1), anchor: .top, proposal: .unspecified)
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .mathAxis, let top = subviews.first?.sizeThatFits(.unspecified) else { return nil }
        return bounds.minY + top.height + gap
    }
}

/// Subviews: the base, what is raised and what is lowered; with `limits` over and under the base.
private struct ScriptLayout: Layout {
    let limits: Bool
    /// The size of the base's letters.
    let font: CGFloat

    private struct Places {
        var size: CGSize = .zero
        var base: CGPoint = .zero, sup: CGPoint = .zero, sub: CGPoint = .zero
        var axis: CGFloat = 0
    }

    private func places(_ subviews: Subviews) -> Places {
        guard subviews.count == 3 else { return Places() }
        let dimensions = subviews[0].dimensions(in: .unspecified)
        let base = CGSize(width: dimensions.width, height: dimensions.height)
        let sup = subviews[1].sizeThatFits(.unspecified), sub = subviews[2].sizeThatFits(.unspecified)
        var out = Places()
        if limits {
            let width = max(base.width, sup.width, sub.width)
            out.size = CGSize(width: width + 2, height: sup.height + base.height + sub.height)
            out.sup = CGPoint(x: (width - sup.width) / 2, y: 0)
            out.base = CGPoint(x: (width - base.width) / 2, y: sup.height)
            out.sub = CGPoint(x: (width - sub.width) / 2, y: sup.height + base.height)
        } else {
            // How far a script reaches into its base: by the letters, so that a tall script stands
            // above the line and one on a tall base stays near its corner.
            let reach = min(base.height * 0.54, font * 0.65)
            let top = max(0, sup.height - reach), bottom = max(0, sub.height - reach)
            out.size = CGSize(width: base.width + max(sup.width, sub.width) + 0.5, height: top + base.height + bottom)
            out.base = CGPoint(x: 0, y: top)
            out.sup = CGPoint(x: base.width + 0.5, y: top + reach - sup.height)
            out.sub = CGPoint(x: base.width + 0.5, y: top + base.height - reach)
        }
        out.axis = out.base.y + dimensions[.mathAxis]
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let found = places(subviews)
        for (index, point) in [found.base, found.sup, found.sub].enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), anchor: .topLeading,
                                  proposal: .unspecified)
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guide == .mathAxis ? bounds.minY + places(subviews).axis : nil
    }
}

private struct RadicalShape: Shape {
    let hook: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 0.5, y: rect.minY + rect.height * 0.62))
        path.addLine(to: CGPoint(x: rect.minX + hook * 0.35, y: rect.minY + rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.minX + hook * 0.6, y: rect.maxY - 1.5))
        path.addLine(to: CGPoint(x: rect.minX + hook, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 1))
        return path
    }
}

/// The colours a formula names; nil leaves the text's own, as do black and white, which would be
/// lost on the page in one of the two appearances.
private func mathColor(_ name: String) -> Color? {
    switch name.lowercased() {
    case "red", "darkred", "maroon": return .red
    case "blue", "navy", "darkblue", "royalblue": return .blue
    case "green", "darkgreen", "forestgreen", "lime": return .green
    case "orange": return .orange
    case "purple", "violet", "magenta", "fuchsia": return .purple
    case "cyan", "teal", "turquoise": return .teal
    case "yellow", "gold", "olive": return .yellow
    case "pink": return .pink
    case "brown": return .brown
    case "gray", "grey", "darkgray", "lightgray", "silver": return .gray
    default:
        guard name.hasPrefix("#"), name.count == 7 || name.count == 4 else { return nil }
        var digits = String(name.dropFirst())
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let value = UInt32(digits, radix: 16), value != 0, value != 0xFFFFFF else { return nil }
        return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}

/// A curly brace along what it spans, its point away from it.
private struct BraceShape: Shape {
    /// The point is below.
    let down: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let flat = down ? rect.minY + 1 : rect.maxY - 1
        let tip = down ? rect.maxY - 1 : rect.minY + 1
        let mid = (flat + tip) / 2
        let bend = min(rect.width / 4, rect.height)
        path.move(to: CGPoint(x: rect.minX, y: flat))
        path.addQuadCurve(to: CGPoint(x: rect.minX + bend, y: mid), control: CGPoint(x: rect.minX, y: mid))
        path.addLine(to: CGPoint(x: rect.midX - bend, y: mid))
        path.addQuadCurve(to: CGPoint(x: rect.midX, y: tip), control: CGPoint(x: rect.midX, y: mid))
        path.addQuadCurve(to: CGPoint(x: rect.midX + bend, y: mid), control: CGPoint(x: rect.midX, y: mid))
        path.addLine(to: CGPoint(x: rect.maxX - bend, y: mid))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: flat), control: CGPoint(x: rect.maxX, y: mid))
        return path
    }
}

/// A bracket as tall as what it holds.
private struct DelimiterShape: Shape {
    let mark: String

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = rect.insetBy(dx: 1, dy: 1)
        func line(_ points: [CGPoint]) {
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        let left = ["(", "[", "{", "⟨", "⌊", "⌈"].contains(mark)
        let near = left ? r.minX : r.maxX, far = left ? r.maxX : r.minX
        switch mark {
        case "(", ")":
            path.move(to: CGPoint(x: far, y: r.minY))
            path.addQuadCurve(to: CGPoint(x: far, y: r.maxY), control: CGPoint(x: near - (far - near) * 0.7, y: r.midY))
        case "[", "]": line([CGPoint(x: far, y: r.minY), CGPoint(x: near, y: r.minY), CGPoint(x: near, y: r.maxY), CGPoint(x: far, y: r.maxY)])
        case "⌊", "⌋": line([CGPoint(x: near, y: r.minY), CGPoint(x: near, y: r.maxY), CGPoint(x: far, y: r.maxY)])
        case "⌈", "⌉": line([CGPoint(x: far, y: r.minY), CGPoint(x: near, y: r.minY), CGPoint(x: near, y: r.maxY)])
        case "⟨", "⟩": line([CGPoint(x: far, y: r.minY), CGPoint(x: near, y: r.midY), CGPoint(x: far, y: r.maxY)])
        case "{", "}":
            let mid = r.midX
            path.move(to: CGPoint(x: far, y: r.minY))
            path.addQuadCurve(to: CGPoint(x: mid, y: r.minY + r.height * 0.2), control: CGPoint(x: mid, y: r.minY))
            path.addLine(to: CGPoint(x: mid, y: r.midY - r.height * 0.1))
            path.addQuadCurve(to: CGPoint(x: near, y: r.midY), control: CGPoint(x: mid, y: r.midY))
            path.addQuadCurve(to: CGPoint(x: mid, y: r.midY + r.height * 0.1), control: CGPoint(x: mid, y: r.midY))
            path.addLine(to: CGPoint(x: mid, y: r.maxY - r.height * 0.2))
            path.addQuadCurve(to: CGPoint(x: far, y: r.maxY), control: CGPoint(x: mid, y: r.maxY))
        case "‖":
            line([CGPoint(x: r.midX - 1.5, y: r.minY), CGPoint(x: r.midX - 1.5, y: r.maxY)])
            line([CGPoint(x: r.midX + 1.5, y: r.minY), CGPoint(x: r.midX + 1.5, y: r.maxY)])
        default:
            line([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.maxY)])
        }
        return path
    }
}
