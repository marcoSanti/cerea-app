import CereaCore
import SwiftUI

/// The one place the web view is still needed: the sign-in page belongs to the identity provider.
/// Once it lands back in Cerea, its session is handed to the native calls.
struct SignInView: View {
    @ObservedObject var app: AppModel
    @State private var checking = RepeatCheck()

    var body: some View {
        if let server = app.server {
            NavigationStack {
                SignInWebView(server: server, learnServer: { await app.learnSignInHost() }, onFinish: { check() })
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("Sign in to \(server.name)")
                    .inlineTitle()
                    .toolbar {
                        ToolbarItem(placement: .barTrailing) {
                            Button("Change server") { Task { await app.changeServer() } }
                        }
                    }
            }
        }
    }

    /// A page that finishes while a check runs may be the one that is signed in: it is checked again.
    private func check() {
        guard checking.request() else { return }
        Task {
            repeat { await app.adoptWebSession() } while checking.finished()
        }
    }
}

/// The web view while signing in, under a bar that says which host's page is on screen: other sites
/// load here then, and none of them may pass for Cerea.
struct SignInWebView: View {
    let server: Server
    var path = ""
    let learnServer: () async -> Server?
    let onFinish: () -> Void
    @State private var page: URL?

    var body: some View {
        let bar = server.addressBar(for: page ?? server.address)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: bar.known ? "lock.fill" : "exclamationmark.triangle.fill")
                // Cut at the front: the end of a host name is the part that says whose it is.
                Text(bar.host).lineLimit(1).truncationMode(.head)
                if !bar.known { Text("Not your Cerea or its sign-in page").bold().layoutPriority(1) }
            }
            .font(.footnote)
            .foregroundStyle(bar.known ? Color.inkMuted : Color.danger)
            .frame(maxWidth: .infinity).padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.sunken)
            CereaWebView(server: server, path: path, signingIn: true, onPage: { page = $0 },
                         learnServer: learnServer, onFinish: onFinish)
        }
    }
}
