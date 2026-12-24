import CereaCore
import SwiftUI

@main
struct CereaPadApp: App {
    @StateObject private var app = AppModel()
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue

    private var scheme: ColorScheme? { Appearance(rawValue: appearance)?.scheme }

    private var root: some View {
        RootView(app: app)
            .preferredColorScheme(scheme)
            .alert("Certificate not trusted or changed", isPresented: Binding(
                get: { app.certificateToTrust != nil }, set: { if !$0 { app.certificateToTrust = nil } }
            ), presenting: app.certificateToTrust) { u in
                Button("Cancel", role: .cancel) {}
                Button("Trust") { app.trust(u) }
            } message: { u in Text("\(u.hostKey)\n\n\(u.fingerprint)") }
    }

    var body: some Scene {
        WindowGroup { root }
            .commands { AppCommands(app: app) }
    }
}

/// The menu commands (also the keyboard shortcuts of an iPad with a keyboard).
struct AppCommands: Commands {
    @ObservedObject var app: AppModel

    private var signedIn: Bool { if case .signedIn = app.auth { return true } else { return false } }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { send(.newChat) }.keyboardShortcut("n").disabled(!signedIn)
        }
        CommandGroup(after: .textEditing) {
            Button("Search Chats") { send(.searchChats) }.keyboardShortcut("f").disabled(!signedIn)
        }
        CommandGroup(before: .toolbar) {
            Button("Refresh") { send(.refresh) }.keyboardShortcut("r").disabled(!signedIn)
        }
    }

    private func send(_ command: AppCommand) {
        app.command = command
    }
}

struct RootView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        if app.server == nil {
            ServerSetupView(store: app.servers)
        } else {
            switch app.auth {
            case .checking: ProgressView().controlSize(.large)
            case .signedOut: SignInView(app: app)
            case .failed(let m): FailedView(message: m, app: app)
            case .signedIn: MainView(app: app)
            }
        }
    }
}

struct FailedView: View {
    let message: String
    @ObservedObject var app: AppModel
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            Text("Cerea could not be reached").font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Try again") { Task { await app.checkSession() } }.buttonStyle(.borderedProminent)
            Button("Change server") { Task { await app.changeServer() } }
        }.padding()
    }
}
