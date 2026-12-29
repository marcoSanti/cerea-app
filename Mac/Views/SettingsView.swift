import AppKit
import SwiftUI

struct MacSettingsView: View {
    @Bindable var store: MacStore
    @AppStorage("appearance", store: AppDefaults.current) private var appearance = "system"
    @AppStorage("textSize", store: AppDefaults.current) private var textSize = TextSize.normal.rawValue
    @AppStorage("menuBarIcon", store: AppDefaults.current) private var menuBarIcon = true
    @AppStorage("chatBackground", store: AppDefaults.current) private var background = ChatBackdrop.Choice.none.rawValue
    @AppStorage(SidebarSurface.key, store: AppDefaults.current) private var sidebarStyle = SidebarSurface.Choice.material.rawValue

    var body: some View {
        TabView(selection: $store.settingsTab) {
            general.tabItem { Label(L("General"), systemImage: "gearshape") }.tag(SettingsTab.general)
            ComputerSettingsView(store: store)
                .tabItem { Label(L("This Computer"), systemImage: "laptopcomputer") }.tag(SettingsTab.computer)
            ChatSettingsView(store: store)
                .tabItem { Label(L("Chats"), systemImage: "bubble.left") }.tag(SettingsTab.chats)
            look.tabItem { Label(L("Appearance"), systemImage: "circle.lefthalf.filled") }.tag(SettingsTab.appearance)
            notifications.tabItem { Label(L("Notifications"), systemImage: "bell") }.tag(SettingsTab.notifications)
            if let context = store.pages, context.revision >= 2 {
                if context.has("usage") {
                    UsageSettingsView(store: store, context: context)
                        .tabItem { Label(L("Usage"), systemImage: "gauge") }.tag(SettingsTab.usage)
                }
                SharedLinksSettingsView(store: store, context: context)
                    .tabItem { Label(L("Shared Links"), systemImage: "link") }.tag(SettingsTab.sharedLinks)
            }
            about.tabItem { Label(L("About"), systemImage: "info.circle") }.tag(SettingsTab.about)
        }
        .frame(width: 600)
        .environment(\.textScale, (TextSize(rawValue: textSize) ?? .normal).scale)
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
            startAtLogin
            if let context = store.pages { GeneralAccountSections(context: context, open: store.actions.openLink) }
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .onAppear { store.actions.readLoginItem() }
        // The user may have changed it in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.actions.readLoginItem()
        }
    }

    private var startAtLogin: some View {
        Section {
            Toggle(L("Start Cerea when you log in"),
                   isOn: Binding(get: { store.loginItem == .on || store.loginItem == .needsApproval },
                                 set: { store.actions.setStartAtLogin($0) }))
            if store.loginItem == .needsApproval {
                HStack {
                    Label(L("Allow Cerea in System Settings to finish."), systemImage: "exclamationmark.circle")
                    Spacer()
                    Button(L("Open System Settings")) { store.actions.openLoginItems() }.tint(.brand)
                }
            }
            if store.loginItemRefused {
                HStack {
                    Label(L("macOS didn't accept the change."), systemImage: "exclamationmark.circle")
                    Spacer()
                    Button(L("Open System Settings")) { store.actions.openLoginItems() }.tint(.brand)
                }
            }
        } footer: {
            Text(L("It starts without opening a window."))
        }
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
                Picker(L("Background"), selection: $background) {
                    Text(L("None")).tag(ChatBackdrop.Choice.none.rawValue)
                    Text(L("Glow")).tag(ChatBackdrop.Choice.glow.rawValue)
                    Text(L("Bold")).tag(ChatBackdrop.Choice.bold.rawValue)
                    Text(L("Starlight")).tag(ChatBackdrop.Choice.starlight.rawValue)
                }
                Picker(L("Sidebar style"), selection: $sidebarStyle) {
                    Text(L("Translucent")).tag(SidebarSurface.Choice.material.rawValue)
                    Text(L("Contrast")).tag(SidebarSurface.Choice.contrast.rawValue)
                    Text(L("Flat")).tag(SidebarSurface.Choice.flat.rawValue)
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
                if store.pages.map({ $0.has("schedules") || $0.has("agentSchedules") }) == true {
                    Toggle(L("A scheduled run ends or is missed"), isOn: $store.notifications.scheduledRuns)
                }
                if store.pages?.has("backgroundTasks") == true {
                    Toggle(L("A background task ends"), isOn: $store.notifications.backgroundTasks)
                }
            }
            Section {
                Toggle(L("Play a sound"), isOn: $store.notifications.sound)
                Button(L("Send a Test Notification")) { store.actions.testNotification() }
                    .disabled(store.notifications.blocked)
            }
            if let context = store.pages { BrowserNotificationSections(store: store, context: context) }
        }
        .formStyle(.grouped)
        .frame(height: 560)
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
