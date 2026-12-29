import CereaCore
import SwiftUI

/// Adding a connector, or changing one of the user's own.
struct ConnectorFormView: View {
    let store: MacStore
    let page: ConnectorsPageModel
    let open: ConnectorForm

    private var adding: Bool { open.id == nil }

    var body: some View {
        @Bindable var form = open.form
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: adding ? L("All Connectors") : L("Back"), asks: form.dirty) { close() }
                Text(verbatim: adding ? L("Add Connector") : L("Edit Connector")).textFont(17, .semibold)
                ResourceFormField(title: L("Name"),
                                  problem: form.refused("name") ? L("Choose another name.") : nil) {
                    TextField(L("Name"), text: $form.value.name, prompt: Text(verbatim: "Notion"))
                        .textFieldStyle(.roundedBorder).labelsHidden()
                }
                ResourceFormField(title: L("Address"), help: adding ? nil : L("A new address drops the sign-ins to it."),
                                  problem: form.refused("url") ? L("Enter an address that begins with https.") : nil) {
                    TextField(L("Address"), text: $form.value.url, prompt: Text(verbatim: "https://mcp.example.com/mcp"))
                        .textFieldStyle(.roundedBorder).labelsHidden().autocorrectionDisabled()
                }
                ResourceFormField(title: L("Description (optional)")) {
                    TextField(L("Description"), text: $form.value.about).textFieldStyle(.roundedBorder).labelsHidden()
                }
                signIn(form)
                if !adding {
                    Toggle(L("Allow apps from this connector"), isOn: $form.value.appsAllowed)
                }
                ResourceFormBar(save: adding ? L("Add") : L("Save"),
                                canSave: form.value.complete(new: adding, from: open.before) && (adding || form.dirty),
                                canDiscard: true, saving: form.saving, problem: form.failure,
                                onSave: { save() }, discard: form.dirty ? L("Discard") : L("Close"),
                                onDiscard: { close() })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder private func signIn(_ form: ResourceForm<ConnectorDraft>) -> some View {
        @Bindable var form = form
        ResourceFormField(title: L("How to sign in"), help: hint(form.value.kind)) {
            Picker(L("How to sign in"), selection: $form.value.kind) {
                // A change can't go back to asking the server.
                if adding || open.before.kind == .automatic { Text(L("Automatic (recommended)")).tag(ConnectorDraft.SignInKind.automatic) }
                Text(L("No sign-in needed")).tag(ConnectorDraft.SignInKind.none)
                Text(L("Access key")).tag(ConnectorDraft.SignInKind.key)
                Text(L("Sign in with my own app details (advanced)")).tag(ConnectorDraft.SignInKind.ownApp)
            }
            .labelsHidden().fixedSize()
        }
        switch form.value.kind {
        case .key:
            ResourceFormField(title: L("Access key"),
                              help: adding ? L("It is stored safely and never shown again.") : L("Leave blank to keep the stored key."),
                              problem: form.refused("key") ? L("Enter the key as the service gave it.") : nil) {
                SecureField(L("Access key"), text: $form.value.key).textFieldStyle(.roundedBorder).labelsHidden()
            }
            ResourceFormField(title: L("Header (optional)"), help: L("Authorization unless the service says otherwise."),
                              problem: form.refused("header") ? L("A header's name has no spaces.") : nil) {
                TextField(L("Header"), text: $form.value.header, prompt: Text(verbatim: "Authorization"))
                    .textFieldStyle(.roundedBorder).labelsHidden().autocorrectionDisabled()
            }
            ResourceFormField(title: L("Before the key (optional)"), problem: form.refused("prefix") ? L("This is too long.") : nil) {
                TextField(L("Before the key"), text: $form.value.prefix, prompt: Text(verbatim: "Bearer "))
                    .textFieldStyle(.roundedBorder).labelsHidden().autocorrectionDisabled()
            }
        case .ownApp:
            ResourceFormField(title: L("Address to give the provider (redirect URI)")) {
                Text(verbatim: page.context.serverAddress.appendingPathComponent("mcp/callback").absoluteString)
                    .textFont(12, design: .monospaced).textSelection(.enabled)
            }
            ResourceFormField(title: L("Client ID"), problem: form.refused("clientId") ? L("Enter the client ID.") : nil) {
                TextField(L("Client ID"), text: $form.value.clientID).textFieldStyle(.roundedBorder).labelsHidden()
                    .autocorrectionDisabled()
            }
            let secretNeeded = !adding && form.value.secretNeeded(from: open.before)
            if !form.value.noSecret {
                ResourceFormField(title: secretNeeded ? L("Client secret") : L("Client secret (if it has one)"),
                                  help: adding || secretNeeded ? nil : L("Leave blank to keep the stored one."),
                                  problem: secretNeeded
                                      ? L("Enter the client secret again: a new address or client ID drops the stored one.")
                                      : nil) {
                    SecureField(L("Client secret"), text: $form.value.clientSecret).textFieldStyle(.roundedBorder).labelsHidden()
                }
            }
            if !adding && open.before.secretStored {
                Toggle(L("This client has no secret"), isOn: $form.value.noSecret)
            }
        default: EmptyView()
        }
        if form.value.kind == .automatic || form.value.kind == .ownApp {
            ResourceFormField(title: L("Scopes (optional)"),
                              help: L("Separated by spaces. Empty asks for everything the connector offers."),
                              problem: form.refused("scopes") ? L("Check the scopes.") : nil) {
                TextField(L("Scopes"), text: $form.value.scopes).textFieldStyle(.roundedBorder).labelsHidden()
                    .autocorrectionDisabled()
            }
        }
    }

    private func hint(_ kind: ConnectorDraft.SignInKind) -> String {
        switch kind {
        case .automatic: L("The connector is asked how it wants you to sign in. If it can, a Sign In button appears.")
        case .none: L("Nothing is sent to sign in.")
        case .key: L("A key from the service.")
        case .ownApp: L("For providers that need you to set up an app first. Create one in their developer settings with the address below, then paste its details here.")
        }
    }

    private func close() {
        store.resourceView.connectorForm = nil
    }

    private func save() {
        let form = open.form, id = open.id, before = open.before
        Task { @MainActor in
            let saved = await form.save { draft in
                if let id { try await page.change(id, draft, from: before) }
                else { try await page.add(draft) }
            }
            if saved, store.resourceView.connectorForm?.form === form { close() }
        }
    }
}
