import CereaCore
import SwiftUI

/// One quota or figure in a line, as in the web interface: whose it is, how much of it is used and the
/// period, with a thin bar under them. The figures go to a line of their own when the label leaves no
/// room: neither is ever cut.
struct QuotaRow: View {
    let entry: UsageReport.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: entry.label).fixedSize()
                    Spacer(minLength: 0)
                    figureText.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.label).fixedSize(horizontal: false, vertical: true)
                    figureText.multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if entry.limit != nil { bar }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.label + ", " + figures))
    }

    private var figureText: some View {
        Text(verbatim: figures).font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }

    private var bar: some View {
        let fraction: Double = entry.unknown == true ? 0 : entry.fraction ?? 0
        return GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.sunken)
                Capsule().fill(fraction >= 0.9 ? Color.danger : Color.brand)
                    .frame(width: space.size.width * fraction)
            }
        }
        .frame(height: 5)
    }

    private var figures: String {
        let text: String
        if entry.noFigures == true {
            text = L("\(counted), figures not shown")
        } else if entry.unknown == true {
            text = L("unknown")
        } else if let limit = entry.limit {
            let most = amount(limit) + (entry.money ? "" : " " + entry.unit)
            if let used = entry.used { text = amount(used) + " / " + most } else { text = most }
        } else if let used = entry.used {
            text = amount(used) + (entry.money ? "" : " " + entry.unit)
        } else {
            text = ""
        }
        return [text, entry.period ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What a shared budget counts, in words: its row has no amount to show it.
    private var counted: String {
        if entry.money || entry.unit == "cost" { return L("spending") }
        if entry.unit == "requests" { return L("requests") }
        if entry.unit == "tokens" { return L("tokens") }
        return entry.unit
    }

    private func amount(_ value: Double) -> String {
        entry.money ? value.formatted(.currency(code: entry.unit))
            : value.formatted(.number.precision(.fractionLength(0...2)))
    }
}
