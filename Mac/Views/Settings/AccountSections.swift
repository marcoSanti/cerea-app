import CereaCore
import SwiftUI

/// General settings that are kept with the account: the server's language, and what only the web
/// interface has.
struct GeneralAccountSections: View {
    let context: PageContext
    let open: (URL) -> Void

    var body: some View {
        let settings = context.userSettings
        AccountSettings(store: settings) { current in
            if !current.languages.isEmpty {
                Section {
                    Picker(L("Language"), selection: Binding(get: { current.language ?? "" },
                                                             set: { settings.change(.language($0.isEmpty ? nil : $0)) })) {
                        Text(L("Same as this device")).tag("")
                        ForEach(current.languages, id: \.self) { Text(verbatim: name($0)).tag($0) }
                    }
                    SettingFailure(store: settings, field: "language")
                } footer: {
                    Text(L("For the web interface and for what the server writes to you. This app follows the language in System Settings."))
                }
            }
        }
        .task { await settings.load() }
        Section {
            Link(L("Connected Apps…"), destination: context.serverAddress.appendingPathComponent("settings/application"))
            Link(L("Privacy"), destination: context.serverAddress.appendingPathComponent("privacy"))
        } footer: {
            Text(L("Connected apps are managed in the web interface."))
        }
        onTheWeb
    }

    @ViewBuilder private var onTheWeb: some View {
        let pages = context.webPages
        if pages.administration != nil || pages.console != nil {
            Section(L("On the web")) {
                if let address = pages.administration { row(L("Administration"), address) }
                if let address = pages.console { row(L("Console"), address) }
            }
        }
    }

    private func row(_ title: String, _ address: URL) -> some View {
        Button { open(address) } label: {
            HStack {
                Text(verbatim: title)
                Spacer()
                Image(systemName: "arrow.up.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(address.absoluteString)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
    }

    private func name(_ code: String) -> String {
        Locale(identifier: code).localizedString(forIdentifier: code) ?? code
    }
}

/// What the account is told about where notifications are on in a browser.
struct BrowserNotificationSections: View {
    let store: MacStore
    let context: PageContext

    var body: some View {
        let settings = context.userSettings
        AccountSettings(store: settings) { current in
            if let choices = current.notifications {
                Section {
                    ForEach(NotificationEvent.allCases, id: \.self) { event in
                        AccountToggle(store: settings, title: Self.title(event), help: Self.help(event),
                                      isOn: choices[event] ?? (event != .chatTurn),
                                      change: { .notification(event, $0) }, field: "notifications/" + event.rawValue)
                    }
                    Button(L("Use These on This Mac")) {
                        func on(_ event: NotificationEvent) -> Bool { choices[event] ?? (event != .chatTurn) }
                        store.notifications.approvals = on(.permission)
                        store.notifications.sessions = on(.agentTurn)
                        store.notifications.scheduledRuns = on(.scheduleRun)
                        store.notifications.backgroundTasks = on(.backgroundTask)
                        store.notifications.replies = on(.chatTurn)
                    }
                } header: {
                    Text(L("In your browsers"))
                } footer: {
                    Text(L("For the browsers where you turned notifications on in the web interface. The choices above are for this Mac."))
                }
            }
        }
        .task { await settings.load() }
    }

    static func title(_ event: NotificationEvent) -> String {
        switch event {
        case .permission: L("An agent needs you")
        case .agentTurn: L("A long agent turn finishes")
        case .scheduleRun: L("A scheduled run finishes")
        case .backgroundTask: L("A background task fails")
        case .chatTurn: L("A long chat reply is ready")
        }
    }

    static func help(_ event: NotificationEvent) -> String {
        switch event {
        case .permission: L("A coding agent waits for your approval or an answer.")
        case .agentTurn: L("A coding agent worked for more than a minute and a half and stopped.")
        case .scheduleRun: L("A scheduled action ran to its end, or could not run.")
        case .backgroundTask: L("A task an agent started in the background ended with an error.")
        case .chatTurn: L("A chat reply that took more than a minute and a half finished.")
        }
    }
}
