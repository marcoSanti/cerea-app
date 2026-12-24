import CereaCore
import SwiftUI

private struct Centred<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content }
                .frame(maxWidth: 380)
                .padding(32)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.page)
    }
}

private struct Mark: View {
    var body: some View {
        Image("Mountain").resizable().scaledToFit().frame(width: 128, height: 42).accessibilityHidden(true)
    }
}

private func faultText(_ c: CertificateState) -> String {
    switch c.fault {
    case .unknownIssuer: L("Your Mac doesn't know who issued the certificate of \(c.host).")
    case .expired: L("The certificate of \(c.host) has expired.")
    case .notYetValid: L("The certificate of \(c.host) isn't valid yet. Check the date on this Mac.")
    case .otherName: L("The certificate of \(c.host) is for another name.")
    case .other: L("Your Mac doesn't trust the certificate of \(c.host).")
    }
}

func setupText(_ problem: SetupProblem) -> String {
    switch problem {
    case .invalidAddress: L("That isn't a server address. Try something like chat.example.org.")
    case .unreachable: L("The server didn't answer. Check the address and your connection.")
    case .notCerea: L("There is no Cerea at this address.")
    case .needsUpdate: L("This server is too old for the app. Ask your administrator to update Cerea.")
    case .insecure: L("Use an https address. Plain http only works on this Mac.")
    case .signInRefused: L("Sign-in was refused. Try again, or ask your administrator.")
    case .signInTimedOut: L("Sign-in took too long. Try again.")
    case .badCertificate: L("Your Mac doesn't trust this server's certificate. Ask your administrator.")
    case .otherAddress: L("This server calls itself by another address. Ask your administrator for the address to use.")
    case .signInFailed: L("Sign-in didn't work. Try again.")
    case .storage: L("Your sign-in couldn't be kept on this Mac.")
    case .signInEnded: L("Your sign-in ended. Sign in again.")
    case .otherAccount: L("That is another account. Using it removes this account's drafts and kept chats.")
    case .removedHereOnly: L("Signed out here. The server couldn't be told, so end this device's sign-in in Cerea on the web.")
    case .signOutFailed: L("The sign-in couldn't be removed from this Mac. It will be tried again when Cerea starts.")
    }
}

struct SetupView: View {
    @Bindable var store: MacStore
    let setup: SetupState
    @State private var address = ""
    @FocusState private var focused: Bool

    var body: some View {
        Centred {
            if let certificate = setup.certificate {
                certificateView(certificate)
            } else {
                Mark()
                Text(L("Connect to Cerea")).textFont(22, .semibold).accessibilityAddTraits(.isHeader)
                Text(L("Enter the address of your Cerea server.")).textFont(13).foregroundStyle(Color.inkMuted)
                TextField(L("chat.example.org"), text: $address)
                    .textFieldStyle(.roundedBorder).controlSize(.large).textFont(14)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit { go() }
                    .disabled(setup.checking)
                    .accessibilityLabel(L("Server address"))
                    .padding(.top, 8)
                if let problem = setup.problem {
                    Label { Text(setupText(problem)).fixedSize(horizontal: false, vertical: true) }
                        icon: { Image(systemName: "exclamationmark.circle.fill") }
                        .textFont(12).foregroundStyle(Color.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if problem == .otherAccount {
                        Button(L("Use This Account")) { store.actions.switchAccount() }
                    }
                }
                Button(action: go) {
                    HStack(spacing: 6) {
                        if setup.checking { ProgressView().controlSize(.small) }
                        Text(setup.checking ? L("Checking…") : L("Continue"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppButtonStyle(kind: .primary, wide: true))
                .keyboardShortcut(.defaultAction)
                .disabled(setup.checking || address.allSatisfy(\.isWhitespace))
                if setup.checking || setup.canReturn {
                    Button(L("Cancel")) { store.actions.cancelSetup() }
                        .buttonStyle(AppButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .navigationTitle("Cerea")
        .onAppear { address = setup.address; focused = true }
        .onChange(of: setup.address) { _, new in address = new }
        // Back to the address once it is refused or given up.
        .onChange(of: setup.checking) { _, checking in if !checking { DispatchQueue.main.async { focused = true } } }
    }

    private func go() {
        let value = address.trimmingCharacters(in: .whitespaces)
        if !value.isEmpty { store.actions.submitServer(value) }
    }

    @ViewBuilder private func certificateView(_ c: CertificateState) -> some View {
        Image(systemName: c.changed ? "exclamationmark.shield.fill" : "lock.shield")
            .textFont(36, .light).foregroundStyle(c.changed ? Color.danger : Color.warn)
        Text(c.changed ? L("The certificate changed") : L("Check this certificate"))
            .textFont(20, .semibold).accessibilityAddTraits(.isHeader)
        Text(c.changed
             ? L("\(c.host) now shows a different certificate from the one you trusted. Continue only if you know why.")
             : faultText(c) + " " + L("Continue only if the fingerprint matches your server's."))
            .textFont(13).foregroundStyle(c.changed ? Color.ink : Color.inkMuted).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        if let previous = c.previous {
            MonoBox(title: L("Trusted before (SHA-256)"), text: previous, lines: nil)
            MonoBox(title: L("Shown now (SHA-256)"), text: c.fingerprint, lines: nil)
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Color.danger, lineWidth: 2))
        } else {
            MonoBox(title: L("SHA-256 fingerprint"), text: c.fingerprint, lines: nil)
        }
        HStack {
            Button(L("Cancel")) { store.actions.cancelSetup() }
                .buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
            Button(c.changed ? L("Trust the New Certificate") : L("Trust This Certificate")) { store.actions.trustCertificate() }
                .buttonStyle(AppButtonStyle(kind: c.changed ? .deny : .plain))
        }
        .padding(.top, 6)
    }
}

struct SigningInView: View {
    @Bindable var store: MacStore
    let server: String

    var body: some View {
        Centred {
            Mark()
            Text(L("Sign in with your browser")).textFont(22, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("Finish signing in to \(server) in the browser window, then come back here."))
                .textFont(13).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView().controlSize(.small).padding(.vertical, 8).accessibilityLabel(L("Waiting"))
            HStack {
                Button(L("Cancel")) { store.actions.cancelSignIn() }.keyboardShortcut(.cancelAction)
                Button(L("Open Browser Again")) { store.actions.reopenSignIn() }
            }
            .controlSize(.large)
        }
        .navigationTitle("Cerea")
    }
}
