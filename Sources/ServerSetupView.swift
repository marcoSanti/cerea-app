import SwiftUI

struct ServerSetupView: View {
    @ObservedObject var store: ServerStore
    @State private var input = ""
    @State private var found: Server?
    @State private var error: String?
    @State private var busy = false
    @State private var untrusted: UntrustedCertificate?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("Logo").resizable().scaledToFit().frame(width: 72, height: 72)
            Text("Cerea").font(.largeTitle.bold())
            Text("Type the site where you use Cerea.").foregroundStyle(.secondary)

            if let u = untrusted {
                VStack(spacing: 10) {
                    Text("Certificate not trusted").font(.headline)
                    Text("\(u.hostKey) uses a certificate that no trusted authority issued, such as a self-signed one. Trust it only if this fingerprint is the one your server shows.")
                        .font(.footnote).multilineTextAlignment(.center)
                    Text(u.fingerprint).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    Button("Trust this certificate") { CertPins.pin(u.hostKey, u.fingerprint); untrusted = nil; find() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Cancel") { untrusted = nil }
                }
                .padding().frame(maxWidth: 460)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else if let s = found {
                VStack(spacing: 8) {
                    Text(s.name).font(.headline)
                    Text(s.address.absoluteString).font(.footnote).foregroundStyle(.secondary)
                    Button("Use this server") { store.save(s) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Change address") { found = nil }
                }
                .padding().frame(maxWidth: 420)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(spacing: 12) {
                    TextField("chat.example.org", text: $input)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).submitLabel(.go).focused($focused)
                        .textFieldStyle(.roundedBorder).onSubmit(find)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                    Button(action: find) {
                        if busy { ProgressView() } else { Text("Continue") }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .frame(maxWidth: 420)
            }
            Spacer()
        }
        .padding()
        .onAppear { focused = true }
    }

    private func find() {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            do { found = try await Discovery.discover(input) }
            catch let u as UntrustedCertificate { untrusted = u }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
