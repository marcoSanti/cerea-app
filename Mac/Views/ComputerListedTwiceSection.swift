import CereaCore
import SwiftUI

/// Settings, "This Computer": this Mac listed twice on the server, and the offer to keep one
/// connection.
@MainActor
struct ComputerListedTwiceSection: View {
    @Bindable var store: MacStore
    let twice: ComputerState.ListedTwice
    @State private var shown = false
    @State private var confirmingKeep = false
    @State private var confirmingOther = false

    private var computer: ComputerState { store.computer }
    private var actions: (any ComputerActions)? { store.computerActions }

    var body: some View {
        Section {
            if twice.later && !shown {
                Button(L("This Mac is listed twice…")) { shown = true }
                    .buttonStyle(.link).textFont(12)
            } else {
                offer
            }
        }
        .confirmationDialog(L("Remove the other connection?"), isPresented: $confirmingKeep) {
            Button(L("Remove the Other One"), role: .destructive) { actions?.keepThisConnection() }
        } message: {
            Text(verbatim: keepWarning)
        }
        .confirmationDialog(L("Use the other connection?"), isPresented: $confirmingOther) {
            Button(L("Use the Other One"), role: .destructive) { actions?.useOtherConnection() }
        } message: {
            Text(verbatim: otherWarning)
        }
    }

    private var offer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("This Mac is listed twice")).textFont(14, .semibold).accessibilityAddTraits(.isHeader)
            note(L("Another app, such as the Cerea desktop app or the command line, has its own connection from this Mac to your server. You can keep one."))
            if twice.other.codingAgents { note(L("The other one also runs coding agents.")) }
            if twice.other.opencodeMissing {
                note(L("The other one's coding agents use opencode, which isn't installed on this Mac for this app to use."))
            }
            buttons
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        Flow(spacing: 8) {
            Button(L("Keep This App's Connection")) { confirmingKeep = true }
                .buttonStyle(AppButtonStyle(kind: .primary))
            Button(L("Use the Other One")) { confirmingOther = true }.buttonStyle(AppButtonStyle())
            Button(L("Not Now")) {
                shown = false
                actions?.keepBothForNow()
            }
            .buttonStyle(AppButtonStyle())
        }
        .disabled(computer.busy)
    }

    private func note(_ words: String) -> some View {
        Text(verbatim: words).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var keepWarning: String {
        var words = L("Your server forgets the other computer, with its workspaces and sessions. The other connection is stopped, and its sign-in on this Mac is set aside.")
        if twice.other.codingAgents { words += " " + L("Its coding agents stop working.") }
        return words
    }

    private var otherWarning: String {
        var words = L("The other app stops connecting this Mac, and Cerea does it from here with that connection. Once that is up, your server forgets this app's computer, with its workspaces and sessions.")
        words += " " + L("The folders shared and the connectors added here are not moved to the other one.")
        if computer.codingAgents { words += " " + L("Coding agents set up here stop working.") }
        if let engine = twice.other.engine {
            words += " " + L("\(ComputerCoding.name(engine)) is installed first, which can take a few minutes.")
        }
        return words
    }
}
