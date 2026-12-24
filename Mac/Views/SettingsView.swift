import AppKit
import SwiftUI

struct MacSettingsView: View {
    @Bindable var store: MacStore
    @AppStorage("appearance", store: AppDefaults.current) private var appearance = "system"
    @AppStorage("textSize", store: AppDefaults.current) private var textSize = TextSize.normal.rawValue
    @AppStorage("menuBarIcon", store: AppDefaults.current) private var menuBarIcon = true

    var body: some View {
        TabView(selection: $store.settingsTab) {
            general.tabItem { Label(L("General"), systemImage: "gearshape") }.tag(SettingsTab.general)
            look.tabItem { Label(L("Appearance"), systemImage: "circle.lefthalf.filled") }.tag(SettingsTab.appearance)
            notifications.tabItem { Label(L("Notifications"), systemImage: "bell") }.tag(SettingsTab.notifications)
            about.tabItem { Label(L("About"), systemImage: "info.circle") }.tag(SettingsTab.about)
        }
        .frame(width: 480)
        .tint(.brandSolid)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }

    private var general: some View {
        Form {
            // Also while a changed certificate is asked about: the account is still held.
            if store.phase == .signedIn || !store.account.name.isEmpty {
                Section(L("Account")) {
                    LabeledContent(L("Name"), value: store.account.name)
                    if !store.account.email.isEmpty { LabeledContent(L("Email"), value: store.account.email) }
                    LabeledContent(L("Server"), value: store.account.server)
                }
                Section {
                    HStack {
                        Button(L("Change Server…")) { store.actions.changeServer() }.tint(.brand)
                        Spacer()
                        Button(L("Sign Out")) { store.actions.signOut() }.tint(.brand)
                    }
                }
            } else {
                Section(L("Account")) {
                    Text(L("Not signed in")).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var look: some View {
        Form {
            Section {
                Picker(L("Theme"), selection: $appearance) {
                    Text(L("System")).tag("system")
                    Text(L("Light")).tag("light")
                    Text(L("Dark")).tag("dark")
                }
                .pickerStyle(.segmented)
                Picker(L("Text size"), selection: $textSize) {
                    ForEach(TextSize.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                Toggle(L("Show Cerea in the menu bar"), isOn: $menuBarIcon)
            } footer: {
                Text(L("Contrast and motion follow System Settings, under Accessibility."))
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var notifications: some View {
        Form {
            if store.notifications.blocked {
                Section {
                    HStack {
                        Label(L("Notifications are off for Cerea."), systemImage: "bell.slash")
                        Spacer()
                        Button(L("Open System Settings")) { store.actions.openSystemNotifications() }.tint(.brand)
                    }
                }
            }
            Section(L("Notify me when")) {
                Toggle(L("A reply is ready"), isOn: $store.notifications.replies)
                Toggle(L("Something waits for your approval"), isOn: $store.notifications.approvals)
                if store.notifications.hasSessions {
                    Toggle(L("An agent session finishes"), isOn: $store.notifications.sessions)
                }
            }
            Section {
                Toggle(L("Play a sound"), isOn: $store.notifications.sound)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var about: some View {
        VStack(spacing: 8) {
            Image("Mountain").resizable().scaledToFit().frame(width: 128, height: 42).accessibilityHidden(true)
            Text(verbatim: "Cerea").font(.title2.weight(.semibold))
            Text(L("Version \(store.about.version)")).foregroundStyle(.secondary).textSelection(.enabled)
            Link(L("Source code and updates"), destination: store.about.project)
            Text(L("Apache License 2.0")).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}
