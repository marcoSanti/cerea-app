import CereaCore
import SwiftUI

/// Pieces of the forms on the Resources pages: a labelled field, a longer text, what the server
/// refused, and Save with Discard.

struct ResourceFormField<Content: View>: View {
    let title: String
    var help: String? = nil
    /// Said under the field when the server refused it.
    var problem: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).textFont(12, .semibold).foregroundStyle(Color.ink)
            content()
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").textFont(12).foregroundStyle(Color.danger)
            }
            if let help {
                Text(verbatim: help).textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text of several lines.
struct ResourceTextArea: View {
    let label: String
    @Binding var text: String
    var height: CGFloat = 160
    var monospaced = false

    var body: some View {
        TextEditor(text: $text)
            .textFont(monospaced ? 12 : 13, design: monospaced ? .monospaced : .default)
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: height)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.line))
            .accessibilityLabel(label)
    }
}

/// Save and Discard under a form, with what went wrong.
struct ResourceFormBar: View {
    var save: String = L("Save")
    let canSave: Bool
    let canDiscard: Bool
    let saving: Bool
    var problem: ResourceFormProblem? = nil
    let onSave: () -> Void
    var discard: String = L("Discard")
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem {
                Label(LiveMapping.words(problem.problem), systemImage: "exclamationmark.circle")
                    .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(save, action: onSave)
                    .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                    .disabled(!canSave || saving)
                Button(discard, action: onDiscard).disabled(!canDiscard || saving)
                if saving { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
        }
    }
}

/// What a list row or a detail says went wrong.
struct ResourceProblemLine: View {
    let problem: LiveProblem?
    var what: String = ""

    var body: some View {
        if let problem {
            Label((what.isEmpty ? "" : what + " ") + LiveMapping.words(problem), systemImage: "exclamationmark.circle")
                .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A small word beside a name.
struct ResourceTag: View {
    let text: String
    var color: Color = .inkMuted

    var body: some View {
        Text(verbatim: text).textFont(10, .medium).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.sunken, in: Capsule())
            .fixedSize()
    }
}

/// A row of a list on a Resources page, opened by pressing it.
struct ResourceRow<Trailing: View>: View {
    let title: String
    var detail: String = ""
    var tags: [ResourceTag] = []
    let open: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: title).textFont(13, .medium).lineLimit(1)
                        ForEach(Array(tags.enumerated()), id: \.offset) { $0.element }
                    }
                    if !detail.isEmpty {
                        Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkMuted).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
            .buttonStyle(RowButtonStyle(selected: false))
            trailing()
        }
    }
}

extension ResourceRow where Trailing == EmptyView {
    init(title: String, detail: String = "", tags: [ResourceTag] = [], open: @escaping () -> Void) {
        self.init(title: title, detail: detail, tags: tags, open: open) { EmptyView() }
    }
}

/// "‹ All models" above a detail.
struct ResourceBackButton: View {
    let title: String
    /// Going back drops something the user wrote: ask first.
    var asks = false
    let back: () -> Void
    @State private var asking = false

    var body: some View {
        Button(action: { if asks { asking = true } else { back() } }) {
            Label(title, systemImage: "chevron.left").textFont(12)
        }
        .buttonStyle(.link)
        .confirmationDialog(L("Discard your changes?"), isPresented: $asking) {
            Button(L("Discard"), role: .destructive, action: back)
            Button(L("Keep Editing"), role: .cancel) {}
        }
    }
}
