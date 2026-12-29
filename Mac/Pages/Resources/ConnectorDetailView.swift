import CereaCore
import SwiftUI

/// One connector in full.
struct ConnectorDetailView: View {
    let store: MacStore
    let page: ConnectorsPageModel
    let connector: ConnectorInfo
    @State private var confirmingDelete = false
    @State private var confirmingSignOut = false
    /// Kept only until it is sent.
    @State private var key = ""

    /// Read in full where it was asked for, with what the list knows until then.
    private var full: ConnectorInfo { page.details[connector.id] ?? connector }
    private var settings: ConnectorInfo.Settings? { full.detail ?? connector.detail }
    private var busy: Bool { page.busy.contains(connector.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Connectors")) { store.resourceView.openConnector = nil }
                header
                ResourceProblemLine(problem: page.problems[connector.id])
                if let error = settings?.lastError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").textFont(12).foregroundStyle(Color.danger)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                facts
                if settings?.auth?.type == "own_key" { ownKey }
                actions
                tools
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .task(id: connector.id) { await page.readDetail(connector.id) }
        .onDisappear { key = "" }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: connector.name).textFont(17, .semibold).textSelection(.enabled)
            if let place = connector.computer {
                Text(L("On \(place.name ?? page.computer(place.id)?.name ?? "")")).textFont(12).foregroundStyle(Color.inkMuted)
            }
            HStack(spacing: 8) {
                ResourceTag(text: connector.stateWords, color: connector.stateColor)
                ConnectorSignInButton(store: store, page: page, connector: connector)
            }
            if connector.locked == true {
                Text(L("Your administrator keeps this on for everyone.")).textFont(12).foregroundStyle(Color.inkMuted)
            } else {
                Toggle(L("Use this connector in your chats"),
                       isOn: Binding(get: { connector.enabled }, set: { page.setEnabled(connector.id, $0) }))
                    .toggleStyle(.switch)
            }
            if let text = settings?.description ?? connector.computer?.description, !text.isEmpty {
                Text(verbatim: text).textFont(13).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            if let url = settings?.url, !url.isEmpty { fact(L("Address"), url) }
            if let place = connector.computer {
                if let transport = place.transport { fact(L("Connection type"), transport) }
                if let reason = place.reason { fact(L("Why"), reason) }
                if let allowed = place.allowedTools { fact(L("Allowed tools"), allowed.joined(separator: ", ")) }
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: name).textFont(12).foregroundStyle(Color.inkFaint)
            Text(verbatim: value).textFont(12).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ownKey: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Your key")).textFont(13, .semibold)
            if settings?.keyRefused == true {
                Label(L("The service did not accept your key. Replace it to use this connector."), systemImage: "key.slash")
                    .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            }
            if let help = settings?.keyHelpText {
                Text(verbatim: help).textFont(12).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let address = settings?.keyHelpUrl, let url = URL(string: address), url.scheme == "https" {
                Button(L("Where to Create a Key")) { store.actions.openLink(url) }.buttonStyle(.link).textFont(12)
            }
            HStack(spacing: 8) {
                SecureField(settings?.credentialStored == true ? L("New key") : L("Your key"), text: $key)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    .onSubmit(send)
                Button(settings?.credentialStored == true ? L("Replace Key") : L("Add Key"), action: send)
                    .disabled(key.isEmpty || busy)
            }
            if settings?.credentialStored == true {
                HStack(spacing: 8) {
                    Button(L("Check Key")) { Task { _ = await page.putKey(connector.id, key: nil) } }.disabled(busy)
                    Button(L("Remove Key…"), role: .destructive) { confirmingSignOut = true }.disabled(busy)
                }
            }
            Text(L("Stored encrypted and used only for your own chats. It is never shown again.")).textFont(11)
                .foregroundStyle(Color.inkFaint)
        }
        .confirmationDialog(L("Remove your key for \(connector.name)?"), isPresented: $confirmingSignOut) {
            Button(L("Remove Key"), role: .destructive) { Task { await page.signOut(connector.id) } }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private func send() {
        guard !key.isEmpty, !busy else { return }
        let typed = key
        Task { if await page.putKey(connector.id, key: typed), key == typed { key = "" } }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if connector.kind != "computer", settings?.auth?.type == "oauth", settings?.credentialStored == true {
                Button(L("Disconnect")) { Task { await page.signOut(connector.id) } }.disabled(busy)
                    .help(L("Drops your sign-in. The connector stays."))
            }
            if connector.kind == "personal" {
                Button(L("Check Again")) { Task { await page.check(connector.id) } }.disabled(busy)
            }
            if settings?.manageable == true {
                Button(L("Edit")) {
                    let draft = ConnectorDraft(full.detail == nil ? connector : full)
                    store.resourceView.connectorForm = ConnectorForm(id: connector.id, before: draft,
                                                                     form: ResourceForm(page.context, draft))
                }
                Button(L("Remove…"), role: .destructive) { confirmingDelete = true }.disabled(busy)
            }
            if busy { ProgressView().controlSize(.small) }
        }
        .confirmationDialog(L("Remove “\(connector.name)”?"), isPresented: $confirmingDelete) {
            Button(L("Remove"), role: .destructive) {
                Task { if await page.delete(connector.id) { store.resourceView.openConnector = nil } }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("You will be signed out of it too."))
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Tools")).textFont(13, .semibold)
            if full.tools.isEmpty {
                Text(connector.kind == "computer" ? L("Tools are listed while the connector is on.") : L("No tools are known yet."))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            } else {
                ForEach(full.tools, id: \.name) { tool in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: tool.name).textFont(12, design: .monospaced).textSelection(.enabled)
                        if let about = tool.description {
                            Text(verbatim: about).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(3)
                        }
                    }
                }
                Text(L("Whether a tool asks you first is set for all of them in Settings, under Chats."))
                    .textFont(11).foregroundStyle(Color.inkFaint)
            }
        }
    }
}
