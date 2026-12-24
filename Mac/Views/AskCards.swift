import AppKit
import CereaCore
import SwiftUI

/// What an approval shows is never read as Markdown, never cut, and hides no character.
private func plain(_ text: String) -> String { PlainText.visible(text) }

/// The frame of an approval or a question: who asks, and what became of it.
private struct AskFrame<Content: View, Details: View>: View {
    let id: String
    let symbol: String
    let title: String
    let askedBy: String?
    let status: AskStatus
    @ViewBuilder var content: Content
    /// What was asked, for an answered one.
    @ViewBuilder var details: Details

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).textFont(13).foregroundStyle(open ? Color.warn : Color.inkFaint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: plain(title)).textFont(14, .semibold)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let askedBy {
                        Text(verbatim: plain(askedBy)).textFont(11, .medium).foregroundStyle(Color.warn)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.warnSubtle, in: RoundedRectangle(cornerRadius: Radius.sm))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            switch status {
            case .open, .sending: content.disabled(status == .sending)
            case .answered(let how, let denied):
                outcome(how, symbol: denied ? "xmark.circle" : "checkmark.circle", color: denied ? .danger : .inkMuted)
            case .expired: outcome(L("No longer waiting"), symbol: "clock", color: .inkMuted)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        // The one thing that needs the user is marked down its side.
        .overlay(alignment: .leading) {
            if open { Capsule().fill(Color.warn).frame(width: 3).padding(.vertical, 12) }
        }
        .background { if open { AskAnchor(id: id) } }
        .accessibilityElement(children: .contain)
    }

    private var open: Bool { status == .open || status == .sending }

    @ViewBuilder private func outcome(_ how: String, symbol: String, color: Color) -> some View {
        Label(how, systemImage: symbol).textFont(12, .medium).foregroundStyle(color)
        FoldRow {
            Text(L("Details")).textFont(12)
        } content: {
            VStack(alignment: .leading, spacing: 10) { details }
        }
    }
}

private struct ActionButtons: View {
    let actions: [ActionState]
    var sending: Bool
    var allowed: Bool = true
    /// A question's "Skip" is not a refusal: only an approval's is marked as one.
    var refusing = true
    let choose: (ActionState) -> Void
    /// Pressed once; the card says the rest.
    @State private var pressed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons; if sending { ProgressView().controlSize(.small) } }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            ForEach(actions.filter { $0.help != nil }) { action in
                Text(verbatim: plain(L("\(action.label): \(action.help ?? "")"))).textFont(11).foregroundStyle(Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(pressed)
        // An answer that did not get through opens the card again.
        .onChange(of: sending) { _, now in if !now { pressed = false } }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(actions) { action in
            Button {
                pressed = true
                choose(action)
                Task { try? await Task.sleep(for: .seconds(2)); if !sending { pressed = false } }
            } label: { Text(verbatim: plain(action.label)) }
                .buttonStyle(AppButtonStyle(kind: action.role == .primary ? .primary
                                            : action.role == .deny && refusing ? .deny : .plain))
                .disabled(action.role != .deny && !allowed)
        }
    }
}

private struct LinkText: View {
    let url: String
    var body: some View {
        Text(verbatim: plain(url)).textFont(12, design: .monospaced)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// What an ask is about.
private struct AskDetails: View {
    let notes: [String]
    let message: String?
    let facts: [FactState]
    let url: String?
    let picture: Data?
    let risks: [RiskState]
    let arguments: String?
    @State private var large = false

    var body: some View {
        ForEach(notes, id: \.self) { note in
            Label {
                Text(verbatim: plain(note)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "info.circle") }
            .textFont(12).foregroundStyle(Color.inkMuted)
        }
        if let message {
            Text(verbatim: plain(message)).textFont(13).lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .directed(by: message)
        }
        if !facts.isEmpty {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    GridRow {
                        Text(verbatim: plain(fact.label)).textFont(12).foregroundStyle(Color.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: plain(fact.value)).textFont(12).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        if let url { LinkText(url: url) }
        if let data = picture, let image = NSImage(data: data) {
            Button { large = true } label: {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Color.line))
            }
            .buttonStyle(.plain)
            .help(L("Show larger"))
            .accessibilityLabel(L("Picture of the page"))
            .sheet(isPresented: $large) { PictureSheet(image: image) { large = false } }
        }
        if !risks.isEmpty {
            Flow(spacing: 6) {
                ForEach(risks, id: \.label) { risk in
                    Label(plain(risk.label), systemImage: risk.warns ? "exclamationmark.triangle" : "powerplug")
                        .textFont(11, .medium).foregroundStyle(risk.warns ? Color.warn : Color.inkMuted)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(risk.warns ? Color.warnSubtle : Color.sunken, in: Capsule())
                }
            }
        }
        if let arguments { MonoBox(title: L("Arguments"), text: plain(arguments), lines: nil) }
    }
}

private struct PictureSheet: View {
    let image: NSImage
    let close: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Picture of the page")).textFont(13, .semibold)
                Spacer()
                Button(L("Done"), action: close).keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image).resizable().scaledToFit().frame(minWidth: 620, maxWidth: max(620, image.size.width))
            }
        }
        .frame(minWidth: 640, idealWidth: 920, minHeight: 440, idealHeight: 640)
    }
}

/// The deadline, counted down; past it the buttons do nothing.
private struct Deadline<Content: View>: View {
    let expires: Date?
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if let expires {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = expires.timeIntervalSince(context.date)
                VStack(alignment: .leading, spacing: 10) {
                    Text(left > 0 ? L("Denied automatically in \(Countdown.clock(left))") : L("Time is up."))
                        .textFont(11).monospacedDigit().foregroundStyle(Color.inkFaint)
                    content(left <= 0)
                }
            }
        } else {
            content(false)
        }
    }
}

/// A radio button or checkbox with an outline that shows. The system's own are nearly the colour of
/// the card while empty, and look switched off.
private struct MarkStyle: ToggleStyle {
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, round: round)
    }

    private struct Face: View {
        let configuration: Configuration
        let round: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.textScale) private var scale

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: round ? 100 : 4, style: .continuous)
            let on = configuration.isOn
            Button { configuration.isOn.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    ZStack {
                        shape.fill(on ? Color.brandSolid : Color.surface)
                        // At least 3:1 on the card, light and dark.
                        shape.strokeBorder(on ? Color.brandSolid : Color.inkFaint, lineWidth: 1.5)
                        if on && round { Circle().fill(Color.onSolid).padding(4.5 * scale) }
                        if on && !round {
                            Image(systemName: "checkmark").textFont(9, .bold).foregroundStyle(Color.onSolid)
                        }
                    }
                    .frame(width: 15 * scale, height: 15 * scale)
                    .alignmentGuide(.firstTextBaseline) { $0.height - 3 }
                    .accessibilityHidden(true)
                    configuration.label
                }
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

struct ApprovalCard: View {
    let approval: ApprovalState
    let actions: MacActions

    private var details: AskDetails {
        AskDetails(notes: approval.notes, message: approval.message, facts: approval.facts, url: approval.url,
                   picture: approval.picture, risks: approval.risks, arguments: approval.arguments)
    }

    var body: some View {
        AskFrame(id: approval.id, symbol: "hand.raised.fill", title: approval.title, askedBy: approval.askedBy,
                 status: approval.status) {
            VStack(alignment: .leading, spacing: 10) {
                details
                Deadline(expires: approval.expires) { over in
                    ActionButtons(actions: approval.actions, sending: approval.status == .sending) {
                        actions.answer(approval.id, $0.id, [:])
                    }
                    .disabled(over)
                }
            }
        } details: { details }
    }
}

struct QuestionCard: View {
    let question: QuestionState
    let actions: MacActions
    /// Chosen and typed here, but kept by the window: rows out of sight are thrown away.
    @Binding var draft: AnswerDraft
    /// The radio button with the keyboard, as field and option.
    @FocusState private var radio: [String]?

    private let otherTag = "\u{0}other"

    private func chosen(_ field: FieldState) -> Set<String> {
        draft.chosen[field.id] ?? (field.initial.isEmpty ? [] : field.kind == .toggle
                                   ? (field.initial.first == "true" ? ["true"] : []) : Set(field.initial))
    }

    private func typed(_ field: FieldState) -> String {
        if let text = draft.typed[field.id] { return text }
        if case .text = field.kind { return field.initial.first ?? "" }
        return ""
    }

    private var values: [String: [String]] {
        var out: [String: [String]] = [:]
        for field in question.fields {
            switch field.kind {
            case .text: out[field.id] = [typed(field)]
            case .toggle: out[field.id] = [chosen(field).isEmpty ? "false" : "true"]
            case .choice(let options, _, _):
                let set = chosen(field)
                var list = options.map(\.value).filter(set.contains)
                if set.contains(otherTag) { list.append(typed(field)) }
                out[field.id] = list
            }
        }
        return out
    }

    private var complete: Bool {
        AnswerRules.complete(required: question.fields.filter(\.required).map(\.id), values: values,
                             others: question.fields.filter { chosen($0).contains(otherTag) }.map(typed))
    }

    private var details: AskDetails {
        AskDetails(notes: question.notes, message: question.message, facts: question.facts, url: question.url,
                   picture: question.picture, risks: question.risks, arguments: question.arguments)
    }

    var body: some View {
        AskFrame(id: question.id, symbol: "questionmark.bubble.fill", title: question.title, askedBy: question.askedBy,
                 status: question.status) {
            VStack(alignment: .leading, spacing: 12) {
                details
                ForEach(question.fields) { field($0) }
                Deadline(expires: question.expires) { over in
                    ActionButtons(actions: question.actions, sending: question.status == .sending, allowed: complete,
                                  refusing: false) {
                        actions.answer(question.id, $0.id, $0.role == .deny ? [:] : values)
                    }
                    .disabled(over)
                }
            }
        } details: { details }
    }

    private func text(_ field: FieldState) -> Binding<String> {
        Binding(get: { typed(field) }, set: { draft.typed[field.id] = $0 })
    }

    private func checked(_ field: FieldState, _ option: String, multiple: Bool) -> Binding<Bool> {
        Binding(get: { chosen(field).contains(option) }, set: { on in
            var set = chosen(field)
            if !multiple { set = on ? [option] : [] }
            else if on { set.insert(option) }
            else { set.remove(option) }
            draft.chosen[field.id] = set
        })
    }

    private func optionText(_ option: OptionState) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: plain(option.label)).textFont(13)
            if let help = option.help {
                Text(verbatim: plain(help)).textFont(11).foregroundStyle(Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func field(_ field: FieldState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: plain(field.label)).textFont(12, .semibold).fixedSize(horizontal: false, vertical: true)
            if let help = field.help {
                Text(verbatim: plain(help)).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
            switch field.kind {
            case .text(let placeholder):
                TextField(placeholder, text: text(field), axis: .vertical)
                    .textFieldStyle(.roundedBorder).textFont(13).lineLimit(1...4)
                    .accessibilityLabel(field.label)
            case .toggle:
                Toggle(L("Yes"), isOn: checked(field, "true", multiple: false)).textFont(13)
                    .toggleStyle(MarkStyle())
            case .choice(let options, let multiple, let other):
                let all = options + (other.map { [OptionState(value: otherTag, label: $0)] } ?? [])
                if multiple {
                    ForEach(all, id: \.value) { option in
                        Toggle(isOn: checked(field, option.value, multiple: true)) { optionText(option) }
                            .toggleStyle(MarkStyle())
                    }
                } else {
                    let choice = Binding(get: { chosen(field).first ?? "" }, set: { draft.chosen[field.id] = [$0] })
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(all, id: \.value) { option in
                            Toggle(isOn: Binding(get: { choice.wrappedValue == option.value },
                                                 set: { _ in choice.wrappedValue = option.value })) { optionText(option) }
                                .toggleStyle(MarkStyle(round: true))
                                .focused($radio, equals: [field.id, option.value])
                        }
                    }
                    // Arrows choose within the group, as in the system's own.
                    .onMoveCommand { direction in
                        guard let at = radio, at.first == field.id, let option = at.last,
                              let next = AnswerRules.neighbour(of: option, in: all.map(\.value),
                                                               forward: direction == .down || direction == .right)
                        else { return }
                        choice.wrappedValue = next
                        radio = [field.id, next]
                    }
                    // VoiceOver has the system's own radio group.
                    .accessibilityRepresentation {
                        Picker(field.label, selection: choice) {
                            ForEach(all, id: \.value) { optionText($0).tag($0.value) }
                        }
                        .pickerStyle(.radioGroup)
                    }
                }
                if chosen(field).contains(otherTag) {
                    TextField(other ?? "", text: text(field)).textFieldStyle(.roundedBorder).textFont(13)
                }
            }
        }
    }
}
