import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings, "This Computer": connecting this Mac, and what chats may use on it.
@MainActor
struct ComputerSettingsView: View {
    @Bindable var store: MacStore
    @State private var confirmingTakeOver = false
    @State private var confirmingDisconnect = false
    @State private var dropping = false
    @State private var connectorsFileFailed = false

    private var computer: ComputerState { store.computer }
    private var actions: (any ComputerActions)? { store.computerActions }

    private var connected: Bool {
        if case .connected = computer.phase { return true }
        return false
    }

    /// Nothing can be connected without a server signed in to.
    private var needsSignIn: Bool {
        store.phase != .signedIn && store.account.name.isEmpty && !connected && computer.phase != .unavailable
    }

    /// The first look ended without the server. The state's row says so and offers the way on, so there
    /// is no message above it that could be dismissed.
    private var checkedOffline: Bool {
        computer.phase == .checking && computer.problem == .offline && !needsSignIn
    }

    var body: some View {
        Form {
            if let problem = computer.problem, !checkedOffline { problemSection(problem) }
            Section {
                // One row, whatever the state.
                VStack(alignment: .leading, spacing: 10) {
                    if needsSignIn {
                        explanation(L("Sign in to Cerea first, then connect this Mac."))
                    } else if let install = computer.takeOverInstall {
                        installing(install)
                    } else {
                        header
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            if let found = computer.leftovers, !needsSignIn { ComputerLeftoversSection(store: store, found: found) }
            if let twice = computer.listedTwice, connected && !needsSignIn && computer.takeOverInstall == nil {
                ComputerListedTwiceSection(store: store, twice: twice)
            }
            if connected && !needsSignIn {
                folders
                connectors
                ComputerCodingSections(store: store)
            }
            if !computer.log.isEmpty { log }
            if !computer.version.isEmpty && !needsSignIn {
                Section {
                    Text(L("Connection software \(computer.version), updated with the app."))
                        .textFont(11).foregroundStyle(Color.inkFaint).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        // One height for every state, so the window does not jump.
        .frame(height: 560)
        .dropDestination(for: URL.self) { urls, _ in
            guard connected else { return false }
            return add(urls)
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping && connected {
                RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                    .strokeBorder(Color.brand, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .overlay(alignment: .bottom) {
                        Text(L("Drop folders to share them"))
                            .textFont(12, .medium).padding(.horizontal, 12).padding(.vertical, 7)
                            .card(radius: Radius.md).padding(.bottom, 14)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { actions?.refresh() }
        // Back from the browser, the Finder or the text editor.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            actions?.refresh()
        }
        .confirmationDialog(L("Stop the other app's connection?"), isPresented: $confirmingTakeOver) {
            Button(L("Stop It and Use It Here")) { actions?.takeOver(stopOther: true) }
        } message: {
            Text(takeOverWarning)
        }
        .alert(L("The connectors file couldn't be opened."), isPresented: $connectorsFileFailed) {
            Button(L("OK"), role: .cancel) {}
        }
        .confirmationDialog(L("Disconnect this Mac?"), isPresented: $confirmingDisconnect) {
            Button(L("Disconnect"), role: .destructive) { actions?.disconnect() }
        } message: {
            Text(computer.codingAgents
                 ? L("Chats stop using its folders and connectors, and your server forgets this Mac. The folders and connectors chosen here are forgotten. Coding agents on this Mac stop working too.")
                 : L("Chats stop using its folders and connectors, and your server forgets this Mac. The folders and connectors chosen here are forgotten."))
        }
    }

    private var takeOverWarning: String {
        var codingAgents = computer.codingAgents
        if case .notConnected(let existing?) = computer.phase { codingAgents = existing.codingAgents }
        if codingAgents {
            return L("The other app stops connecting this Mac, and Cerea does it from here. Your coding agents keep working.")
        }
        return L("The other app stops connecting this Mac, and Cerea does it from here.")
    }

    // MARK: State

    @ViewBuilder private var header: some View {
        switch computer.phase {
        case .checking:
            if checkedOffline {
                let words = ComputerWords.problem(.offline)
                title(words.title, symbol: "exclamationmark.triangle")
                explanation(words.detail)
                Button(L("Try Again")) { actions?.dismissProblem(); actions?.refresh() }
                    .buttonStyle(AppButtonStyle(kind: .primary))
            } else {
                waiting(L("Checking this Mac…"))
            }
        case .unavailable:
            title(L("This Mac can't be connected with this copy of Cerea"), symbol: "exclamationmark.triangle")
            explanation(L("A part it needs is missing. Download the latest release of Cerea."))
            Link(L("Get Cerea"), destination: store.about.project).textFont(13)
        case .notAllowed:
            title(L("Connecting a computer isn't available to you"), symbol: "lock")
            explanation(L("Your server doesn't offer it. Ask whoever runs your server: it may need a newer version of Cerea."))
            Button(L("Check Again")) { actions?.refresh() }.buttonStyle(AppButtonStyle())
        case .notConnected(let existing):
            if let existing {
                title(L("This Mac is already set up"), symbol: "laptopcomputer")
                explanation(L("Another app, such as the Cerea desktop app or the command line, connected this Mac to your server. Cerea can use that connection, so your Mac is not listed twice."))
                if existing.inUse { explanation(L("That app is connected now.")) }
                if existing.codingAgents { explanation(L("It also runs coding agents, which keep working.")) }
                if let engine = existing.engine { explanation(installFirst(engine)) }
                if existing.opencodeMissing {
                    explanation(L("Its coding agents use opencode, which isn't installed on this Mac for this app to use. You can still press Use It, but agents won't work until opencode is installed."))
                    Link(L("How to Install It"), destination: ComputerLinks.opencode).textFont(12)
                }
                Flow(spacing: 8) {
                    Button(L("Use It")) {
                        if existing.inUse { confirmingTakeOver = true } else { actions?.takeOver(stopOther: false) }
                    }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    Button(L("Connect This Mac on Its Own")) { actions?.connect() }.buttonStyle(AppButtonStyle())
                    spinner
                }
                .disabled(computer.busy)
                explanation(L("With a connection of its own, this Mac is listed twice on your server, and the other app's connection stays as it is."))
            } else {
                title(L("This Mac is not connected"), symbol: "laptopcomputer")
                explanation(L("Connecting lets your chats use the folders and connectors you choose on this Mac. You sign in once in your browser."))
                HStack(spacing: 8) {
                    Button(L("Connect This Mac")) { actions?.connect() }.buttonStyle(AppButtonStyle(kind: .primary))
                    spinner
                }
                .disabled(computer.busy)
            }
        case .signingIn:
            waiting(L("Waiting for your browser"))
            explanation(L("Finish signing in there, then come back here."))
            Button(L("Cancel")) { actions?.cancelConnect() }.buttonStyle(AppButtonStyle())
                .keyboardShortcut(.cancelAction)
        case .connected(let run):
            running(run)
        }
    }

    private func installFirst(_ engine: String) -> String {
        engine == "vibe"
            ? L("Its coding agents use Vibe, so Use It installs Vibe first. This can take a few minutes, and Vibe needs the program uv. The other app's connection keeps working until then.")
            : L("Its coding agents use \(ComputerCoding.name(engine)), so Use It installs \(ComputerCoding.name(engine)) first. This can take a few minutes. The other app's connection keeps working until then.")
    }

    /// The engine installed before the other app's connection is stopped.
    @ViewBuilder private func installing(_ install: ComputerState.TakeOverInstall) -> some View {
        waiting(L("Installing \(ComputerCoding.name(install.engine))…"))
        if !install.line.isEmpty { explanation(ComputerWords.plain(install.line)) }
        explanation(L("The other app's connection keeps working meanwhile."))
        Button(L("Cancel")) { actions?.cancelConnect() }.buttonStyle(AppButtonStyle())
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func running(_ run: ComputerState.Run) -> some View {
        let status = ComputerWords.status(run)
        let name = computer.name.isEmpty ? L("This Mac") : computer.name
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer").textFont(20).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name).textFont(14, .semibold).textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    dot(status.tone)
                    Text(verbatim: status.words).textFont(12).foregroundStyle(Color.inkMuted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Status"))
                .accessibilityValue(status.words)
            }
            Spacer(minLength: 0)
            spinner
        }
        switch run {
        case .heldByAnother:
            explanation(L("Something else on this Mac holds this connection, such as the Cerea desktop app or a command in Terminal. It starts here again when that lets go."))
        case .failed(let line):
            explanation(L("The connection didn't start, or kept stopping. Press Start to try again. Its last message:"))
            if !line.isEmpty {
                Text(verbatim: ComputerWords.plain(line))
                    .textFont(11, design: .monospaced).foregroundStyle(Color.ink)
                    .textSelection(.enabled).lineLimit(4).truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.dangerSubtle, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            }
        default:
            EmptyView()
        }
        Flow(spacing: 8) {
            switch run {
            case .off, .failed:
                Button(L("Start")) { actions?.start() }.buttonStyle(AppButtonStyle(kind: .primary))
            case .heldByAnother:
                Button(L("Stop It and Use It Here")) { confirmingTakeOver = true }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                Button(L("Try Again")) { actions?.start() }.buttonStyle(AppButtonStyle())
            case .starting, .running:
                Button(L("Stop")) { actions?.stop() }.buttonStyle(AppButtonStyle())
            }
            Button(L("Disconnect…")) { confirmingDisconnect = true }.buttonStyle(AppButtonStyle(kind: .deny))
        }
        .disabled(computer.busy && !computer.confirming)
    }

    private func title(_ words: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).textFont(15).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: words).textFont(14, .semibold).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func explanation(_ words: String) -> some View {
        Text(verbatim: words).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func waiting(_ words: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(verbatim: words).textFont(14, .semibold)
        }
    }

    /// Keeps its place while nothing is under way.
    private var spinner: some View {
        ProgressView().controlSize(.small)
            .opacity(computer.busy ? 1 : 0)
            .accessibilityLabel(L("Working…"))
            .accessibilityHidden(!computer.busy)
    }

    @ViewBuilder private func dot(_ tone: ComputerWords.Tone) -> some View {
        switch tone {
        case .busy: LiveDot().accessibilityHidden(true)
        case .good: circle(.ok)
        case .warn: circle(.warn)
        case .bad: circle(.danger)
        case .idle: circle(.inkFaint)
        }
    }

    private func circle(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }

    private func problemSection(_ problem: ComputerState.Problem) -> some View {
        let words = ComputerWords.problem(problem)
        return Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").textFont(13).foregroundStyle(Color.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: words.title).textFont(13, .medium)
                    explanation(words.detail)
                    if problem == .offline {
                        Button(L("Try Again")) { actions?.dismissProblem(); actions?.refresh() }
                            .buttonStyle(AppButtonStyle())
                    }
                    if problem == .signInAgain {
                        Button(L("Sign In Again")) { store.signInForComputer() }.buttonStyle(AppButtonStyle())
                    }
                }
                .textSelection(.enabled)
                Spacer(minLength: 0)
                IconButton(symbol: "xmark", label: L("Dismiss"), size: 9) { actions?.dismissProblem() }
            }
        }
    }

    // MARK: Folders

    private var folders: some View {
        Section {
            Toggle(isOn: Binding(get: { computer.foldersOn }, set: { actions?.setFoldersOn($0) })) {
                Text(L("Use shared folders in chats")).textFont(13)
            }
            .disabled(computer.busy || computer.folders.isEmpty)
            if computer.foldersHeld {
                explanation(L("Your shared folders come back when the server has confirmed this Mac."))
            } else if computer.folders.isEmpty {
                explanation(L("No folders yet. Add one, or drop it here."))
            }
            ForEach(computer.folders) { folder in folderRow(folder) }
            Button(L("Add Folder…")) { chooseFolders() }.buttonStyle(AppButtonStyle())
                .disabled(computer.busy)
        } header: {
            Text(L("Shared folders"))
        } footer: {
            Text(computer.foldersOn || computer.folders.isEmpty
                 ? L("Chats can read these folders. Turn on Allow changes to let them edit the files too.")
                 : L("Chats don't use these folders now. Turn on Use shared folders in chats to use them."))
        }
    }

    private func folderRow(_ folder: ComputerState.Folder) -> some View {
        let name = URL(fileURLWithPath: folder.path).lastPathComponent
        let path = (folder.path as NSString).abbreviatingWithTildeInPath
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: folder.missing ? "exclamationmark.triangle" : "folder")
                .textFont(15).foregroundStyle(folder.missing ? Color.warn : Color.inkMuted)
                .frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                Text(verbatim: path).textFont(11).foregroundStyle(Color.inkFaint)
                    .lineLimit(1).truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                if folder.missing {
                    Text(L("Not found. Put it back, or remove it.")).textFont(11).foregroundStyle(Color.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .help(folder.path)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Toggle(isOn: Binding(get: { folder.write }, set: { actions?.setFolder(folder.path, write: $0) })) {
                Text(L("Allow changes")).textFont(11)
            }
            .toggleStyle(.switch).controlSize(.mini)
            .accessibilityLabel(L("Allow changes in \(name)"))
            .disabled(computer.busy || folder.missing)
            IconButton(symbol: "minus.circle", label: L("Remove \(name)")) { actions?.removeFolder(folder.path) }
                .disabled(computer.busy)
        }
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = L("Add")
        let target = store.computerActions
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                for url in panel.urls { target?.addFolder(url.path, write: false) }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    /// Folders only; files and links are left out.
    private func add(_ urls: [URL]) -> Bool {
        let folders = urls.filter { url in
            var directory: ObjCBool = false
            return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
                && directory.boolValue
        }
        for url in folders { actions?.addFolder(url.path, write: false) }
        return !folders.isEmpty
    }

    // MARK: Connectors

    private var connectors: some View {
        Section {
            if computer.connectors.isEmpty {
                explanation(L("No connectors yet. Add them in the connectors file."))
            }
            ForEach(computer.connectors) { connector in connectorRow(connector) }
            Button(L("Edit Connectors File…")) { editConnectors() }.buttonStyle(AppButtonStyle())
        } header: {
            Text(L("Connectors"))
        }
    }

    private func connectorRow(_ connector: ComputerState.Connector) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: connector.name).textFont(13, .medium)
                if !connector.summary.isEmpty {
                    Text(verbatim: ComputerWords.plain(connector.summary)).textFont(11).foregroundStyle(Color.inkFaint)
                        .lineLimit(2)
                }
                connectorStatus(connector.status)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if connector.status == .signInNeeded {
                Button(L("Sign In")) { actions?.signInConnector(connector.id) }.buttonStyle(AppButtonStyle())
                    .accessibilityLabel(L("Sign in to \(connector.name)"))
                    .disabled(connector.changing)
            }
            if connector.status == .signingIn {
                Button(L("Cancel")) { actions?.cancelConnectorSignIn(connector.id) }.buttonStyle(AppButtonStyle())
                    .accessibilityLabel(L("Cancel the sign-in to \(connector.name)"))
            }
            ProgressView().controlSize(.small)
                .opacity(connector.changing || connector.status == .signingIn ? 1 : 0)
                .accessibilityHidden(true)
            Toggle(connector.name, isOn: Binding(get: { connector.enabled },
                                                 set: { actions?.setConnector(connector.id, enabled: $0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .disabled(connector.changing)
        }
    }

    @ViewBuilder private func connectorStatus(_ status: ComputerState.Connector.Status) -> some View {
        switch status {
        case .ready:
            connectorLine(L("Ready"), color: .inkMuted)
        case .signInNeeded:
            connectorLine(L("Sign-in needed"), color: .warn)
        case .signingIn:
            connectorLine(L("Waiting for your browser"), color: .inkMuted)
        case .failed(let why):
            connectorLine(ComputerWords.plain(why), color: .danger)
        }
    }

    private func connectorLine(_ words: String, color: Color) -> some View {
        Text(verbatim: words).textFont(11).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// The user's editor for this kind of file, or TextEdit when none is set.
    private func editConnectors() {
        guard let actions else { return }
        guard let path = actions.connectorsFile() else {
            connectorsFileFailed = true
            return
        }
        let url = URL(fileURLWithPath: path)
        let workspace = NSWorkspace.shared
        if workspace.urlForApplication(toOpen: url) != nil {
            workspace.open(url)
        } else if let editor = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            workspace.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Log

    private var log: some View {
        let text = computer.log.joined(separator: "\n")
        return Section {
            DisclosureGroup(isExpanded: $store.computerLogOpen) {
                VStack(alignment: .trailing, spacing: 6) {
                    ScrollView {
                        Text(verbatim: text)
                            .textFont(11, design: .monospaced).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 160)
                    .environment(\.layoutDirection, .leftToRight)
                    .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityLabel(L("Log"))
                    CopyButton(text: text, label: L("Copy the log"), showsTitle: true)
                }
            } label: {
                Text(L("Log")).textFont(13)
            }
        }
    }
}
