import CereaCore
import SwiftUI

/// The sections of a settings form that show the account's settings: they wait until the settings are
/// read, and say when they can't be.
struct AccountSettings<Content: View>: View {
    let store: SettingsStore
    @ViewBuilder var content: (CereaCore.Settings) -> Content

    var body: some View {
        if let settings = store.settings {
            content(settings)
        } else if case .failed(let problem) = store.phase {
            Section {
                HStack {
                    Label(LiveMapping.words(problem), systemImage: "exclamationmark.circle")
                    Spacer()
                    Button(L("Try Again")) { Task { await store.load() } }.tint(.brand)
                }
            }
        } else {
            Section {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Reading your settings…")).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Said under a choice the server refused: what is shown is what it still holds.
struct SettingFailure: View {
    let store: SettingsStore
    let field: String

    var body: some View {
        if let problem = store.failures[field] {
            Label(L("Not saved.") + " " + LiveMapping.words(problem), systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(Color.danger)
        }
    }
}

/// A switch of the account with a line under it that says what it does.
struct AccountToggle: View {
    let store: SettingsStore
    let title: String
    var help: String? = nil
    let isOn: Bool
    let change: (Bool) -> SettingsStore.Change
    let field: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: Binding(get: { isOn }, set: { store.change(change($0)) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                    if let help {
                        Text(verbatim: help).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            SettingFailure(store: store, field: field)
        }
    }
}
