import AppKit
import CereaCore
import SwiftUI

extension MacStore {
    /// The computer whose galopin this app runs.
    func isThisMac(_ computer: AgentComputer) -> Bool {
        guard let id = self.computer.machineID else { return false }
        return computer.machineID == id
    }

    /// Its galopin is the app's own, and not another one that holds this Mac's pairing.
    func runsHere(_ computer: AgentComputer) -> Bool {
        if case .connected(.heldByAnother) = self.computer.phase { return false }
        return isThisMac(computer)
    }
}

/// The line under a computer in the sidebar while its galopin is outdated, or an upgrade has
/// something to say. A click opens the details.
struct GalopinLine: View {
    let store: MacStore
    let computer: AgentComputer

    private enum Said {
        case running, done(String), failed, outdated(String)
    }

    private var said: Said? {
        guard computer.status != .unconfirmed, let info = computer.galopin else { return nil }
        if let run = info.run {
            switch run.state {
            case .running: return .running
            case .done: return .done(info.version ?? run.target)
            case .failed: return .failed
            }
        }
        return info.outdated ? .outdated(info.version ?? "") : nil
    }

    var body: some View {
        if let said {
            Button { store.code.sheet = .upgrade(computer: computer.id) } label: { line(said) }
                .buttonStyle(RowButtonStyle(selected: false))
                .accessibilityHint(L("Shows how to upgrade it"))
        }
    }

    @ViewBuilder private func line(_ said: Said) -> some View {
        HStack(spacing: 6) {
            switch said {
            case .running:
                ProgressView().controlSize(.mini)
                Text(L("Upgrading galopin…")).foregroundStyle(Color.inkMuted)
            case .done(let version):
                Image(systemName: "checkmark.circle").foregroundStyle(Color.inkMuted)
                Text(L("galopin updated to \(version)")).foregroundStyle(Color.inkMuted)
            case .failed:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.danger)
                Text(L("galopin upgrade didn't complete")).foregroundStyle(Color.danger)
            case .outdated(let version):
                Image(systemName: "arrow.up.circle").foregroundStyle(Color.warn)
                Text(L("Older galopin (\(version))")).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 0)
        }
        .textFont(11)
        .lineLimit(1)
        .padding(.leading, 28).padding(.trailing, 6).frame(minHeight: 24)
    }
}

/// Upgrading galopin on one computer: what it is at, the button or the way to do it there, and how
/// an upgrade started from here went.
struct GalopinUpgradeSheet: View {
    let store: MacStore
    let computer: String
    @State private var model: GalopinUpgradeModel?

    private var found: AgentComputer? { store.agents.computer(computer) }
    private var advice: UpgradeAdvice? {
        guard let found, let info = found.galopin else { return nil }
        return GalopinUpgrade.advice(info, thisMac: store.runsHere(found))
    }

    var body: some View {
        let name = found?.name ?? ""
        CodeSheetFrame(title: L("Upgrade galopin")) {
            Text(verbatim: name).textFont(12).foregroundStyle(Color.inkMuted)
            if let info = found?.galopin { state(info, name: name) }
            if model?.unconfirmed == true {
                Text(L("The connection dropped before the computer answered: it may not have started."))
                    .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            }
            CodeProblemLine(problem: model?.problem)
        } buttons: {
            if model?.busy == true { ProgressView().controlSize(.small) }
            Button(L("Close")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
            if advice == .button {
                Button(L("Upgrade")) { start() }.keyboardShortcut(.defaultAction).disabled(model?.busy != false)
            }
        }
        .task { if let context = store.pages { model = GalopinUpgradeModel(context, computer: computer) } }
    }

    private func start() {
        Task {
            guard await model?.start() == true else { return }
            store.agentsActions?.reload()
        }
    }

    @ViewBuilder private func state(_ info: GalopinInfo, name: String) -> some View {
        if let run = info.run { result(run, info: info, name: name) }
        if let advice { offer(advice, version: info.version ?? "") }
        if info.run == nil && !info.outdated {
            Text(L("galopin is up to date.")).textFont(12)
        }
    }

    @ViewBuilder private func result(_ run: GalopinInfo.Run, info: GalopinInfo, name: String) -> some View {
        switch run.state {
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Upgrading \(name). It goes offline for about a minute."))
                    .textFont(12).fixedSize(horizontal: false, vertical: true)
            }
        case .done:
            let version = info.version ?? run.target
            Label(L("Updated to \(version)."), systemImage: "checkmark.circle").textFont(12)
        case .failed:
            Label(L("The upgrade did not complete."), systemImage: "exclamationmark.triangle")
                .textFont(12).foregroundStyle(Color.danger)
            let log = GalopinUpgrade.logHint
            Text(L("The upgrade log is on the computer: \(log)")).textFont(11).foregroundStyle(Color.inkMuted)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func offer(_ advice: UpgradeAdvice, version: String) -> some View {
        switch advice {
        case .button:
            let to = store.pages?.version ?? ""
            if !version.isEmpty && !to.isEmpty {
                words(L("galopin goes from \(version) to \(to)."))
            }
            words(L("galopin restarts on this computer and it goes offline for about a minute. Its pairing and settings are kept."))
        case .comesWithThisApp:
            words(L("This galopin is part of the Cerea app on this Mac, and the next version of the app brings a newer one. There is nothing to install or remove."))
        case .desktopApp:
            words(L("galopin is part of the Cerea app on that computer: update the app there. If it is the Electron app, get the latest build from the release page."))
            releases
        case .retiredConnector:
            words(L("This computer runs the retired Cerea connector app. Install the Cerea desktop app instead, which runs galopin and upgrades with it."))
            releases
        case .docker:
            words(L("This computer runs galopin in a Docker container. Pull the new image, stop and remove the container, then run the docker command you paired it with again."))
            if let pull = GalopinUpgrade.dockerPull(version: store.pages?.version) { command(pull) }
        case .launchd:
            words(L("galopin runs as a launchd service on this computer. In a terminal there, run galopin service uninstall, then this command, then galopin service install with the flags you gave it before."))
            curl
        case .foreground:
            words(L("galopin was started by hand on this computer. Run this in a terminal outside galopin:"))
            curl
        case .command:
            words(L("This computer runs an older galopin. Run this on it; its pairing and settings are kept:"))
            curl
        }
    }

    @ViewBuilder private var curl: some View {
        if let server = store.pages?.serverAddress { command(GalopinUpgrade.command(server: server)) }
    }

    private var releases: some View {
        Button(L("Release Page")) { store.actions.openLink(GalopinUpgrade.releases) }.buttonStyle(.link).textFont(12)
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).textFont(12).fixedSize(horizontal: false, vertical: true)
    }

    private func command(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: text).textFont(11, design: .monospaced).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(symbol: "doc.on.doc", label: L("Copy Command"), size: 11) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .padding(8)
        .card(radius: Radius.sm)
    }
}
