import CereaCore
import AppKit
import SwiftUI

/// Resources, Connectors.
struct ConnectorsPageView: View {
    let store: MacStore
    let context: PageContext

    var body: some View {
        let page = store.resourceView.model(context, "connectors") { ConnectorsPageModel($0) }
        let view = store.resourceView
        Group {
            if let form = view.connectorForm {
                ConnectorFormView(store: store, page: page, open: form)
            } else if let id = view.openConnector, let connector = page.connector(id) {
                ConnectorDetailView(store: store, page: page, connector: connector)
            } else {
                ConnectorListView(store: store, page: page)
            }
        }
        .task { await page.load() }
        // Coming back from the browser.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await page.load() }
        }
    }
}

extension ConnectorInfo {
    /// The state in the user's words.
    var stateWords: String {
        switch status {
        case "ready": L("Ready")
        case "needs_sign_in": detail?.auth?.type == "own_key" ? L("No key yet") : L("Needs sign-in")
        case "name_clash": L("Same name as another connector: rename it")
        case "unavailable": L("Unavailable")
        default: L("Unknown")
        }
    }

    var stateColor: Color {
        switch status {
        case "ready": .ok
        case "needs_sign_in", "name_clash": .warn
        default: .inkMuted
        }
    }

    var canSignIn: Bool {
        if let can = detail?.canSignIn { return can }
        return kind == "computer" && status == "needs_sign_in"
    }
}

private struct ConnectorListView: View {
    let store: MacStore
    let page: ConnectorsPageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Other apps and services the assistant can use in your chats.")).textFont(12).foregroundStyle(Color.inkMuted)
                Spacer(minLength: 8)
                Button(L("Add Connector")) {
                    let draft = ConnectorDraft()
                    store.resourceView.connectorForm = ConnectorForm(id: nil, before: draft, form: ResourceForm(page.context, draft))
                }
            }
            ListStates(phase: page.phase, empty: page.connectors.isEmpty && page.computers.isEmpty,
                       nothing: L("No connectors yet. Add one and sign in to it."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        section(L("Your Connectors"), page.own)
                        section(L("Provided"), page.provided)
                        if page.computersOffered { ComputersSectionView(store: store, page: page) }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ connectors: [ConnectorInfo]) -> some View {
        if !connectors.isEmpty {
            Text(verbatim: title).textFont(12, .semibold).foregroundStyle(Color.inkMuted)
                .padding(.top, 10).accessibilityAddTraits(.isHeader)
            ForEach(connectors) { ConnectorRow(store: store, page: page, connector: $0, title: $0.name) }
        }
    }
}

/// A connector in a list: its state, its switch and what it needs.
struct ConnectorRow: View {
    let store: MacStore
    let page: ConnectorsPageModel
    let connector: ConnectorInfo
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ResourceRow(title: title,
                        detail: connector.detail?.description ?? connector.computer?.description ?? connector.detail?.url ?? "",
                        tags: [ResourceTag(text: connector.stateWords, color: connector.stateColor)],
                        open: { store.resourceView.openConnector = connector.id }) {
                ConnectorSignInButton(store: store, page: page, connector: connector)
                if connector.locked == true {
                    ResourceTag(text: L("Always on"))
                        .help(L("Your administrator keeps this on for everyone."))
                } else {
                    Toggle(L("Use \(title) in your chats"),
                           isOn: Binding(get: { connector.enabled }, set: { page.setEnabled(connector.id, $0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            ResourceProblemLine(problem: page.problems[connector.id])
        }
    }
}

struct ConnectorSignInButton: View {
    let store: MacStore
    let page: ConnectorsPageModel
    let connector: ConnectorInfo

    var body: some View {
        if page.signingIn.contains(connector.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Waiting for your browser…")).textFont(11).foregroundStyle(Color.inkMuted)
                Button(L("Cancel")) { page.cancelSignIn(connector.id) }.controlSize(.small)
            }
        } else if connector.status == "needs_sign_in" && connector.canSignIn {
            Button(L("Sign In")) { page.signIn(connector.id) { store.actions.openLink($0) } }.controlSize(.small)
                .accessibilityLabel(L("Sign in to \(connector.name)"))
        }
    }
}
