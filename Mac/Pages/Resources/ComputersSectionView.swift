import CereaCore
import AppKit
import SwiftUI

/// The user's computers, as connectors.
struct ComputersSectionView: View {
    let store: MacStore
    let page: ConnectorsPageModel
    @State private var removing: ComputerListing?
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("On Your Computers")).textFont(12, .semibold).foregroundStyle(Color.inkMuted)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if page.canAddComputer {
                    Button(L("Add a Computer…")) { adding.toggle() }.controlSize(.small)
                        .popover(isPresented: $adding, arrowEdge: .bottom) {
                            AddComputerView(store: store, server: page.context.serverAddress)
                        }
                }
            }
            .padding(.top, 14)
            Text(L("Connectors that run on your own computers, used in your chats while the computer is connected."))
                .textFont(11).foregroundStyle(Color.inkFaint)
            if page.computers.isEmpty {
                Text(L("No computer is connected yet.")).textFont(12).foregroundStyle(Color.inkMuted).padding(.vertical, 6)
            }
            if page.browserExtensionOffered { BrowserExtensionCard(store: store, context: page.context) }
            ForEach(page.computers) { card($0) }
        }
        .confirmationDialog(removing?.pending == true ? L("Reject “\(removing?.name ?? "")”?")
                                                      : L("Remove “\(removing?.name ?? "")”?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { computer in
            Button(computer.pending == true ? L("Reject") : L("Remove"), role: .destructive) {
                Task { await page.remove(computer: computer.id) }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: { computer in
            Text(computer.agents?.used == true
                 ? L("This also ends coding agents on that computer. Its connectors leave your chats and it must be enrolled again.")
                 : L("Its connectors leave your chats and it must be enrolled again. If the computer is lost, also end its sign-in where you sign in to Cerea."))
        }
    }

    private func card(_ computer: ComputerListing) -> some View {
        let busy = page.busy.contains(computer.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: computer.kind == "browser" ? "globe"
                      : computer.kind == "cloud_environment" ? "cloud" : "laptopcomputer")
                    .foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                Text(verbatim: computer.name).textFont(13, .medium).lineLimit(1)
                if computer.pending == true { ResourceTag(text: L("Waiting for your approval"), color: .warn) }
                else { ResourceTag(text: computer.online == true ? L("Online") : L("Offline"),
                                   color: computer.online == true ? .ok : .inkMuted) }
                if computer.enrollAgain != nil { ResourceTag(text: L("Must be enrolled again"), color: .warn) }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                if computer.removable != false && computer.pending != true {
                    Button(L("Remove…")) { removing = computer }.controlSize(.small).disabled(busy)
                        .accessibilityLabel(L("Remove \(computer.name)"))
                }
            }
            ResourceProblemLine(problem: page.problems[computer.id])
            if computer.pending == true { approval(computer, busy) }
            if computer.enrollAgain != nil {
                Text(L("Run “galopin enroll” on it again.")).textFont(11).foregroundStyle(Color.inkMuted)
            }
            browser(computer, busy)
            if computer.agents?.used == false && computer.agents?.switchable == true {
                Button(L("Use for Coding Agents")) { Task { await page.useForAgents(computer: computer.id) } }
                    .controlSize(.small).disabled(busy)
            }
            ForEach(page.connectors(on: computer)) {
                ConnectorRow(store: store, page: page, connector: $0, title: $0.computer?.server ?? $0.name)
            }
        }
        .padding(10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.line))
    }

    @ViewBuilder private func approval(_ computer: ComputerListing, _ busy: Bool) -> some View {
        if computer.agents?.used == true {
            Text(L("A computer that runs coding agents is approved in the web interface.")).textFont(11)
                .foregroundStyle(Color.inkMuted)
            HStack {
                Button(L("Open the Web Interface")) { store.actions.openAgentsOnTheWeb() }.controlSize(.small)
                Button(L("Reject…")) { removing = computer }.controlSize(.small).disabled(busy)
            }
        } else {
            Text(L("Approve it only if you connected it yourself.")).textFont(11).foregroundStyle(Color.inkMuted)
            HStack {
                Button(L("Approve")) { Task { await page.confirm(computer: computer.id) } }.controlSize(.small).disabled(busy)
                Button(L("Reject…")) { removing = computer }.controlSize(.small).disabled(busy)
            }
        }
    }

    @ViewBuilder private func browser(_ computer: ComputerListing, _ busy: Bool) -> some View {
        if page.context.has("browser"), let state = computer.connectors?.browser {
            HStack(spacing: 8) {
                Text(verbatim: browserWords(state, computer.connectors?.browserReason)).textFont(11).foregroundStyle(Color.inkMuted)
                Toggle(L("Use for browsing by default"),
                       isOn: Binding(get: { computer.connectors?.browserDefault == true },
                                     set: { on in Task { await page.setBrowserDefault(computer: computer.id, on) } }))
                    .toggleStyle(.checkbox).controlSize(.small).disabled(busy)
                Button(L("Open Browser")) { Task { await page.openBrowser(computer: computer.id) } }
                    .controlSize(.small).disabled(busy || (state != "ready" && state != "busy"))
            }
            if page.openedBrowser == computer.id {
                Text(L("Opened on \(computer.name).")).textFont(11).foregroundStyle(Color.inkMuted)
            }
        }
    }

    private func browserWords(_ state: String, _ reason: String?) -> String {
        // Only older servers say this.
        if reason == "outdated" { return L("Browser: an old version. Update galopin on that computer.") }
        return switch state {
        case "ready": L("Browser: ready")
        case "busy": L("Browser: in use by a task")
        case "offline": L("Browser: set up but not running")
        default: L("Browser: not responding")
        }
    }
}

/// The commands that connect another computer, to copy there.
struct AddComputerView: View {
    let store: MacStore
    let server: URL

    private var address: String {
        var text = server.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("On that computer, in a terminal:")).textFont(13, .semibold)
            command(L("Install galopin"), "curl -fsSL '\(address)/galopin/install.sh' | sh")
            command(L("Enroll it for connectors"), "~/.local/bin/galopin enroll --connectors-only --cerea '\(address)'")
            command(L("Keep it running"), "~/.local/bin/galopin run")
            Text(L("This Mac is connected from Settings, under This Computer.")).textFont(11).foregroundStyle(Color.inkFaint)
            if let guide = URL(string: "https://paoloviviani.github.io/Cerea/docs/local-connectors/") {
                Button(L("Guide")) { store.actions.openLink(guide) }.buttonStyle(.link).textFont(12)
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private func command(_ title: String, _ text: String) -> some View {
        CommandBox(title: title, text: text, what: title)
    }
}

/// The browser extension: what it is for, its download, and how to load it into Chrome or Edge.
struct BrowserExtensionCard: View {
    let store: MacStore
    let context: PageContext
    @State private var stepsShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Let the assistant use your browser")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("Add the Cerea extension to Chrome or Edge. The assistant can then do tasks in one group of tabs, signed in to sites as you are, and asks you before anything that commits."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            Text(L("Needs Chrome or Edge 125 or newer on a computer.")).textFont(11).foregroundStyle(Color.inkFaint)
            HStack(spacing: 8) {
                Button(L("Download the Extension")) {
                    store.actions.openLink(context.client.webPage("api/v2/browser-extension/download"))
                }
                .buttonStyle(AppButtonStyle(kind: .primary))
                Button(stepsShown ? L("Hide the Steps") : L("How to Install")) { stepsShown.toggle() }
                    .buttonStyle(AppButtonStyle())
            }
            if stepsShown { steps }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(Color.line))
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            step(1, L("Unzip the file into a folder of its own and keep it: the browser reads the extension from there."))
            step(2, L("Open the extensions page of Chrome or Edge and turn on Developer mode."))
            CommandBox(text: "chrome://extensions", what: "chrome://extensions")
            CommandBox(text: "edge://extensions", what: "edge://extensions")
            step(3, L("Choose Load unpacked and pick the unzipped folder."))
            step(4, L("Click the Cerea button in the toolbar, enter this address and sign in."))
            CommandBox(text: context.serverAddress.absoluteString, what: L("The server's address"))
            Text(L("The browser then appears on this page.")).textFont(11).foregroundStyle(Color.inkMuted)
            Text(L("To update, download it again, replace the files in the folder and choose Reload on the extensions page."))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let guide = URL(string: "https://paoloviviani.github.io/Cerea/docs/browser-extension/") {
                Button(L("Browser Extension Guide")) { store.actions.openLink(guide) }.buttonStyle(.link).textFont(12)
            }
        }
        .padding(.top, 4)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(number).").textFont(12, .semibold)
            Text(verbatim: text).textFont(12).fixedSize(horizontal: false, vertical: true)
        }
    }
}
