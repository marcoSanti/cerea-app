import CereaCore
import SwiftUI

/// A failure said where it happened.
struct ProblemLine: View {
    let problem: LiveProblem?

    var body: some View {
        if let problem {
            Label(LiveMapping.words(problem), systemImage: "exclamationmark.triangle")
                .textFont(12).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A titled part of a settings page.
struct PageSection<Content: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).textFont(14, .semibold).accessibilityAddTraits(.isHeader)
                if let note {
                    Text(verbatim: note).textFont(12).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Under a form with unsaved changes: Save and Discard.
struct SaveBar: View {
    let shown: Bool
    let saving: Bool
    let canSave: Bool
    let problem: LiveProblem?
    let save: () -> Void
    let discard: () -> Void

    var body: some View {
        if shown {
            HStack(spacing: 10) {
                if let problem { ProblemLine(problem: problem) }
                else { Text(L("You have unsaved changes.")).textFont(12).foregroundStyle(Color.inkMuted) }
                Spacer(minLength: 8)
                if saving { ProgressView().controlSize(.small) }
                Button(L("Discard"), action: discard).buttonStyle(AppButtonStyle()).disabled(saving)
                Button(L("Save"), action: save).buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut("s", modifiers: .command).disabled(saving || !canSave)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .card(radius: Radius.md)
            .padding(.vertical, 8)
        }
    }
}
