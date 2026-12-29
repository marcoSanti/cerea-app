import CereaCore
import SwiftUI

/// What an earlier setup left on this Mac, with the two answers. In "This Computer" until answered.
@MainActor
struct ComputerLeftoversSection: View {
    @Bindable var store: MacStore
    let found: ComputerState.Leftovers
    @State private var startAtLogin = true

    var body: some View {
        let words = ComputerWords.leftovers(found)
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: words.title).textFont(13, .medium)
                Text(verbatim: words.detail).textFont(12).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if found.service {
                    Toggle(isOn: $startAtLogin) { Text(L("Start Cerea at login instead")).textFont(12) }
                        .toggleStyle(.checkbox)
                }
                HStack {
                    Button(L("Remove It")) {
                        if found.service && startAtLogin { store.actions.setStartAtLogin(true) }
                        store.computerActions?.answerLeftovers(remove: true)
                    }
                    .buttonStyle(AppButtonStyle())
                    Button(L("Keep It")) { store.computerActions?.answerLeftovers(remove: false) }
                        .buttonStyle(AppButtonStyle())
                }
                .disabled(store.computer.busy)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The same question in the main window, once each time the app is open. "Not Now" leaves it in
/// "This Computer".
@MainActor
struct ComputerLeftoversQuestion: ViewModifier {
    @Bindable var store: MacStore
    @State private var shown: ComputerState.Leftovers?
    @State private var asked = false

    func body(content: Content) -> some View {
        content
            .onChange(of: store.computer.leftovers, initial: true) { _, found in
                // Answered in "This Computer": the question here goes too.
                guard let found else { shown = nil; return }
                guard !asked else { return }
                asked = true
                shown = found
            }
            .alert(shown.map { ComputerWords.leftovers($0).title } ?? "",
                   isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }),
                   presenting: shown) { found in
                if found.service {
                    Button(L("Remove It and Start Cerea at Login")) {
                        store.actions.setStartAtLogin(true)
                        store.computerActions?.answerLeftovers(remove: true)
                    }
                }
                Button(L("Remove It")) { store.computerActions?.answerLeftovers(remove: true) }
                Button(L("Keep It")) { store.computerActions?.answerLeftovers(remove: false) }
                Button(L("Not Now"), role: .cancel) {}
            } message: { found in
                Text(verbatim: ComputerWords.leftovers(found).detail)
            }
    }
}
