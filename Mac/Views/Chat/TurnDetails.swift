import AppKit
import CereaCore
import SwiftUI

/// The answer with its lists, tables and links, for a mail or a text editor; the Markdown stays
/// for everything that takes plain text.
@MainActor
func copyAsRichText(_ markdown: String) {
    let html = RichText.html(markdown)
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(html, forType: .html)
    // Every character of the text is escaped, and the HTML loads nothing.
    if let text = NSAttributedString(html: Data(html.utf8), documentAttributes: nil),
       let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) {
        board.setData(rtf, forType: .rtf)
    }
    board.setString(markdown, forType: .string)
}

enum TurnWords {
    static func count(_ value: Int?) -> String { value.map { $0.formatted() } ?? "—" }

    static func duration(_ milliseconds: Double?) -> String {
        guard let milliseconds else { return "—" }
        if milliseconds < 1000 { return L("\(Int(milliseconds.rounded())) ms") }
        return L("\((milliseconds / 1000).formatted(.number.precision(.fractionLength(1)))) s")
    }

    static func speed(_ value: Double?) -> String {
        value.map { L("\($0.formatted(.number.precision(.fractionLength(0...1)))) tokens/s") } ?? "—"
    }

    static func cost(_ cost: String?, currency: String?) -> String {
        guard let cost, !cost.isEmpty else { return "—" }
        guard cost.allSatisfy({ $0.isNumber || $0 == "." }), let value = Decimal(string: cost, locale: Locale(identifier: "en_US_POSIX")) else {
            return ToolSteps.line(cost, max: 40)
        }
        guard let currency, currency.count == 3 else {
            // Servers write a zero with all its decimals ("0.000000000000").
            let number = value.formatted(.number.precision(.fractionLength(2...6)))
            return ToolSteps.line([number, currency ?? ""].filter { !$0.isEmpty }.joined(separator: " "), max: 40)
        }
        return value.formatted(.currency(code: currency).precision(.fractionLength(2...6)))
    }

    /// A token count in thousands once it is large, as the web interface shows it beside a cost.
    static func tokens(_ count: Int) -> String {
        guard count >= 1000 else { return count.formatted() }
        return L("\((Double(count) / 1000).formatted(.number.precision(.fractionLength(0...1))))k")
    }

    static func kind(_ type: String, _ count: Int) -> String {
        let one = count == 1
        return switch type {
        case "PERSON": one ? L("name") : L("names")
        case "LOCATION": one ? L("place") : L("places")
        case "EMAIL_ADDRESS": one ? L("email address") : L("email addresses")
        case "PHONE_NUMBER": one ? L("phone number") : L("phone numbers")
        case "IBAN_CODE": one ? L("bank account number") : L("bank account numbers")
        case "IT_FISCAL_CODE": one ? L("fiscal code") : L("fiscal codes")
        case "IT_IDENTITY_CARD": one ? L("identity card number") : L("identity card numbers")
        case "IT_PASSPORT": one ? L("passport number") : L("passport numbers")
        case "IT_DRIVER_LICENSE": one ? L("driving licence number") : L("driving licence numbers")
        case "CREDIT_CARD": one ? L("card number") : L("card numbers")
        case "DATE_TIME": one ? L("date") : L("dates")
        default: type
        }
    }

    static func rule(_ rule: Redaction.Rule?) -> String? {
        guard let rule else { return nil }
        if rule.owner == "user" { return rule.name.map { L("your rule “\($0)”") } ?? L("your rule") }
        if rule.owner == "admin" { return rule.name.map { L("admin rule “\($0)”") } ?? L("admin rule") }
        return rule.name
    }

    static func summary(_ redaction: Redaction) -> String {
        let parts = redaction.groups.map { group in
            let items = group.kinds.map { "\($0.count) \(kind($0.type, $0.count))" }.joined(separator: ", ")
            return rule(group.rule).map { "\(items) (\($0))" } ?? items
        }
        return L("Hidden from the model: \(parts.joined(separator: "; ")).")
    }

    static func line(_ entity: Redaction.Entity) -> String {
        var parts = ["\(entity.count) \(kind(entity.type, entity.count))"]
        switch entity.mode {
        case .restored: parts.append(L("restored in the answer"))
        case .hidden: parts.append(L("kept hidden"))
        case .refused: parts.append(L("request refused"))
        case nil: break
        }
        for source in entity.sources {
            switch source {
            case .message: parts.append(L("from your message"))
            case .tool: parts.append(L("from a tool result"))
            case .other(let word): parts.append(L("from \(word)"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// The dot under an answer and what it opens: model, tokens, time, cost and what was hidden.
struct TurnDetailsButton: View {
    let message: MessageState
    let store: MacStore
    @State private var shown = false

    private var redaction: Redaction? { Redaction(message.stats?.redaction) }

    private var label: String {
        if redaction?.blocked == true { return L("Turn details: the request was refused") }
        if redaction?.applied == true { return L("Turn details: values were hidden from the model") }
        return L("Turn details")
    }

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: redaction?.blocked == true ? "exclamationmark.shield.fill"
                  : redaction?.applied == true ? "eye.slash" : "info.circle")
                .textFont(11)
                .foregroundStyle(redaction?.blocked == true ? Color.danger : redaction?.applied == true ? Color.warn : Color.inkFaint)
                .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .popover(isPresented: $shown) { TurnDetailsView(message: message, store: store) }
    }
}

struct TurnDetailsView: View {
    let message: MessageState
    let store: MacStore
    @State private var cost: MessageCost?
    @State private var reading = false

    private var redaction: Redaction? { Redaction(message.stats?.redaction) }

    var body: some View {
        let stats = message.stats
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Turn details")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                row(L("Model"), stats?.model ?? "—")
                if let route = message.route {
                    row(L("Route"), [route.route, route.provider].compactMap { $0 }.joined(separator: " · "))
                }
                if let input = stats?.inputTokens, let cached = stats?.cachedInputTokens, cached > 0 {
                    row(L("Input tokens"), L("\(TurnWords.count(max(0, input - cached))) new + \(TurnWords.count(cached)) cached"))
                } else {
                    row(L("Input tokens"), TurnWords.count(stats?.inputTokens))
                }
                row(L("Output tokens"), TurnWords.count(stats?.outputTokens))
                if let reasoning = stats?.reasoningTokens { row(L("Reasoning tokens"), TurnWords.count(reasoning)) }
                if (stats?.subAgentCalls ?? 0) > 0 {
                    row(L("Helpers"), L("\(TurnWords.count(stats?.subAgentInputTokens)) in · \(TurnWords.count(stats?.subAgentOutputTokens)) out"))
                }
                row(L("Time to first token"), TurnWords.duration(stats?.firstTokenMs))
                row(L("Speed"), TurnWords.speed(stats?.tokensPerSecond))
                row(L("Cost"), costText)
                if let date = stats?.at.map({ Date(timeIntervalSince1970: $0 / 1000) }) ?? message.time {
                    row(L("Time"), date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if stats?.stoppedAt != nil { Text(L("Stopped at this turn's limit")).textFont(12, .medium) }
            if let redaction { hidden(redaction) }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .task {
            // What the gateway settled, asked once when the reply only has a provisional sum.
            guard message.stats?.costSource != "gateway", let read = store.chatActions.cost else { return }
            reading = true
            cost = await read(message.id)
            reading = false
        }
    }

    private var costText: String {
        if let cost, cost.available, cost.cost != nil { return TurnWords.cost(cost.cost, currency: cost.currency) }
        if let stored = message.stats?.cost { return TurnWords.cost(stored, currency: message.stats?.costCurrency) }
        return reading ? "…" : "—"
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).textFont(11).foregroundStyle(Color.inkMuted)
            Text(verbatim: value).textFont(11).textSelection(.enabled).gridColumnAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private func hidden(_ redaction: Redaction) -> some View {
        Divider()
        Text(L("Hidden values")).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
        if redaction.blocked {
            Text(L("The request was refused: it held values that must not be sent.")).textFont(11, .medium)
                .fixedSize(horizontal: false, vertical: true)
        }
        if redaction.applied && !redaction.entities.isEmpty {
            Text(verbatim: TurnWords.summary(redaction)).textFont(11).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(redaction.entities.enumerated()), id: \.offset) { _, entity in
                Text(verbatim: TurnWords.line(entity)).textFont(11).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if !redaction.applied {
            Text(L("Nothing was hidden in this turn.")).textFont(11)
        }
    }
}
