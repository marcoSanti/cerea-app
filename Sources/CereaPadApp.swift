import SwiftUI

@main
struct CereaPadApp: App {
    @StateObject private var app = AppModel()
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                .preferredColorScheme(Appearance(rawValue: appearance)?.scheme)
                .alert("Certificate not trusted or changed", isPresented: Binding(
                    get: { app.certificateToTrust != nil }, set: { if !$0 { app.certificateToTrust = nil } }
                ), presenting: app.certificateToTrust) { u in
                    Button("Cancel", role: .cancel) {}
                    Button("Trust") { app.trust(u) }
                } message: { u in Text("\(u.hostKey)\n\n\(u.fingerprint)") }
        }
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
