import AppKit
import CereaCore
import SwiftUI

/// What an approval shows is never read as Markdown and hides no character. What is folded says so.
private func plain(_ text: String) -> String { PlainText.visible(text) }

/// An optional line with something to read: an empty one would draw its frame around nothing.
private func written(_ text: String?) -> String? {
    text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
}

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
                        .accessibilityAddTraits(.isHeader)
                        .selectableWhenPointed()
                        .fixedSize(horizontal: false, vertical: true)
                    if let askedBy = written(askedBy) {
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
        // Several can stand in one list.
        .foldPlace(id)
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
            ForEach(actions.filter { written($0.help) != nil }) { action in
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
            .selectableWhenPointed()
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
    let asked: AskedCommand
    @State private var large = false

    var body: some View {
        ForEach(notes, id: \.self) { note in
            Label {
                Text(verbatim: plain(note)).selectableWhenPointed().fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "info.circle") }
            .textFont(12).foregroundStyle(Color.inkMuted)
        }
        if let message = written(message) {
            Text(verbatim: plain(message)).textFont(13).lineSpacing(3)
                .selectableWhenPointed()
                .fixedSize(horizontal: false, vertical: true)
                .directed(by: message)
        }
        if let command = asked.command {
            MonoBox(title: L("Command"), text: plain(command), lines: 12).foldPlace("command")
        }
        if !facts.isEmpty {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    GridRow {
                        Text(verbatim: plain(fact.label)).textFont(12).foregroundStyle(Color.inkFaint)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: plain(fact.value)).textFont(12).selectableWhenPointed()
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        if let url = written(url) { LinkText(url: url) }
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
        if let details = asked.details {
            let box = MonoBox(title: L("Arguments"), text: plain(PlainText.arguments(details)), lines: 12)
                .foldPlace("arguments")
            // Only what goes with a command waits behind a click: without one this is all there is to read.
            if asked.command == nil || asked.unusual { box } else {
                FoldRow { Text(L("Show details")).textFont(12) } content: { box }.foldPlace("details")
            }
        }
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
                   picture: approval.picture, risks: approval.risks, asked: approval.asked)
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

/// A date, or a date and time: empty until one is chosen.
private struct DateAnswer: View {
    let label: String
    @Binding var text: String
    let time: Bool

    var body: some View {
        if let date = AnswerRules.date(text, time: time) {
            HStack(spacing: 8) {
                DatePicker(label, selection: Binding(get: { date }, set: { text = AnswerRules.text($0, time: time) }),
                           displayedComponents: time ? [.date, .hourAndMinute] : [.date])
                    .labelsHidden().datePickerStyle(.stepperField).textFont(13)
                    .accessibilityLabel(label)
                Button(L("Clear")) { text = "" }.buttonStyle(.link).textFont(12)
                    .accessibilityLabel(L("Clear \(label)"))
            }
        } else {
            Button(time ? L("Choose Date and Time…") : L("Choose Date…")) { text = AnswerRules.text(Date(), time: time) }
                .accessibilityLabel(L("Choose a date for \(label)"))
        }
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
            // A box nobody touched is not a "no": the server's own default then applies.
            case .toggle: out[field.id] = !field.required && field.initial.isEmpty && draft.chosen[field.id] == nil
                ? [] : [chosen(field).isEmpty ? "false" : "true"]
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
            && question.fields.allSatisfy { AnswerRules.problem(values[$0.id] ?? [], $0.limits) == nil }
    }

    /// The model's choices are asked one at a time, as in the web interface.
    private var stepping: Bool {
        question.stepped && !question.fields.isEmpty && question.fields.allSatisfy {
            if case .choice = $0.kind { return true }
            return false
        }
    }

    private var step: Int { max(0, min(draft.step, question.fields.count - 1)) }

    private func answered(_ field: FieldState) -> Bool {
        AnswerRules.complete(required: [field.id], values: values,
                             others: chosen(field).contains(otherTag) ? [typed(field)] : [])
    }

    private func go(to next: Int) {
        draft.step = next
        AccessibilityNotification.Announcement(question.fields[next].label).post()
    }

    private var details: AskDetails {
        AskDetails(notes: question.notes, message: question.message, facts: question.facts, url: question.url,
                   picture: question.picture, risks: question.risks, asked: question.asked)
    }

    var body: some View {
        AskFrame(id: question.id, symbol: "questionmark.bubble.fill", title: question.title, askedBy: question.askedBy,
                 status: question.status) {
            VStack(alignment: .leading, spacing: 12) {
                details
                if stepping {
                    steps
                } else {
                    ForEach(question.fields) { field($0) }
                    Deadline(expires: question.expires) { over in
                        buttons(question.actions, allowed: complete).disabled(over)
                    }
                }
            }
        } details: { details }
    }

    private func buttons(_ shown: [ActionState], allowed: Bool) -> some View {
        ActionButtons(actions: shown, sending: question.status == .sending, allowed: allowed, refusing: false) {
            actions.answer(question.id, $0.id, $0.role == .deny ? [:] : values)
        }
    }

    @ViewBuilder private var steps: some View {
        let count = question.fields.count
        let current = question.fields[step]
        HStack(spacing: 8) {
            if count > 1 {
                Text(L("\(String(step + 1)) of \(String(count))")).textFont(11).monospacedDigit()
                    .foregroundStyle(Color.inkFaint)
            }
            Spacer(minLength: 0)
            Button { draft.folded.toggle() } label: {
                Image(systemName: draft.folded ? "chevron.down" : "chevron.up").textFont(11)
                    .frame(width: 22, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Color.inkFaint)
            .help(draft.folded ? L("Expand question") : L("Minimize question"))
            .accessibilityLabel(draft.folded ? L("Expand question") : L("Minimize question"))
        }
        if draft.folded {
            Text(verbatim: plain(current.label)).textFont(12).foregroundStyle(Color.inkMuted).lineLimit(1)
        } else {
            field(current).id(current.id)
        }
        Deadline(expires: question.expires) { over in
            VStack(alignment: .leading, spacing: 8) {
                if !draft.folded {
                    HStack(spacing: 8) {
                        if step > 0 {
                            Button { go(to: step - 1) } label: { Label(L("Back"), systemImage: "arrow.left") }
                                .buttonStyle(AppButtonStyle(kind: .plain))
                        }
                        if step < count - 1 {
                            Button(L("Next")) { go(to: step + 1) }
                                .buttonStyle(AppButtonStyle(kind: .primary))
                                .disabled(!answered(current))
                        }
                    }
                }
                // Sending is on the last question; declining is on every one.
                buttons(step == count - 1 && !draft.folded ? question.actions : question.actions.filter { $0.role == .deny },
                        allowed: complete)
            }
            .disabled(over)
        }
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
            if let help = written(option.help) {
                Text(verbatim: plain(help)).textFont(11).foregroundStyle(Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func field(_ field: FieldState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: plain(field.label)).textFont(12, .semibold).fixedSize(horizontal: false, vertical: true)
            if let help = written(field.help) {
                Text(verbatim: plain(help)).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
            switch field.kind {
            case .text(let placeholder):
                if let format = field.limits.format, format == "date" || format == "date-time" {
                    DateAnswer(label: field.label, text: text(field), time: format == "date-time")
                } else {
                    TextField(field.limits.format == "email" ? L("name@example.com") : placeholder,
                              text: text(field), axis: .vertical)
                        .textFieldStyle(.roundedBorder).textFont(13).lineLimit(1...4)
                        .accessibilityLabel(field.label)
                }
            case .toggle:
                Toggle(L("Yes"), isOn: checked(field, "true", multiple: false)).textFont(13)
                    .toggleStyle(MarkStyle())
            case .choice(let options, let multiple, let other):
                let all = options + (other.map { [OptionState(value: otherTag, label: $0)] } ?? [])
                if multiple {
                    let full = field.limits.maxItems.map { chosen(field).count >= $0 } ?? false
                    ForEach(all, id: \.value) { option in
                        Toggle(isOn: checked(field, option.value, multiple: true)) { optionText(option) }
                            .toggleStyle(MarkStyle())
                            .disabled(full && !chosen(field).contains(option.value))
                    }
                    if let most = field.limits.maxItems {
                        Text(field.limits.minItems.map { L("Choose up to \(String(most)), at least \(String($0)).") }
                             ?? L("Choose up to \(String(most))."))
                            .textFont(11).foregroundStyle(Color.inkFaint)
                    }
                } else {
                    let choice = Binding(get: { chosen(field).first ?? "" }, set: { draft.chosen[field.id] = [$0] })
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(all, id: \.value) { option in
                            Toggle(isOn: Binding(get: { choice.wrappedValue == option.value },
                                                 set: { _ in
                                choice.wrappedValue = option.value
                                if stepping, option.value != otherTag, step < question.fields.count - 1 {
                                    go(to: step + 1)
                                }
                            })) { optionText(option) }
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
                        // Cut after the change, so that the field shows what is kept.
                        .onChange(of: typed(field), initial: true) { _, now in
                            if now.utf16.count > AnswerRules.maxOtherLength {
                                text(field).wrappedValue = AnswerRules.limited(now)
                            }
                        }
                }
            }
            if let problem = AnswerRules.problem(values[field.id] ?? [], field.limits) {
                Text(words(problem)).textFont(11).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func words(_ problem: AnswerProblem) -> String {
        switch problem {
        case .notMail: L("Enter a mail address.")
        case .notAddress: L("Enter a full address, for example https://example.com.")
        case .notDate: L("Choose a date.")
        case .notNumber: L("Enter a number.")
        case .notWhole: L("Enter a whole number.")
        case .below(let least): L("Enter \(least.formatted(.number.grouping(.never))) or more.")
        case .above(let most): L("Enter \(most.formatted(.number.grouping(.never))) or less.")
        case .tooShort(let least): L("Enter at least \(String(least)) characters.")
        case .tooLong(let most): L("Enter at most \(String(most)) characters.")
        case .tooFew(let least): L("Choose at least \(String(least)).")
        case .tooMany(let most): L("Choose up to \(String(most)).")
        }
    }
}
