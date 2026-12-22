import SwiftUI

/// The one place the web view is still needed: the sign-in page belongs to the identity provider.
/// Once it lands back in Cerea, its session is handed to the native calls.
struct SignInView: View {
    @ObservedObject var app: AppModel
    @State private var checking = false

    var body: some View {
        if let server = app.server {
            NavigationStack {
                CereaWebView(server: server, onFinish: { check() })
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("Sign in to \(server.name)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Change server") { Task { await app.changeServer() } }
                        }
                    }
            }
        }
    }

    private func check() {
        guard !checking else { return }
        checking = true
        Task { await app.adoptWebSession(); checking = false }
    }
}
