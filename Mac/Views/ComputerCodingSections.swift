import AppKit
import CereaCore
import SwiftUI

/// Settings, "This Computer": coding agents on this Mac, and their engines.
@MainActor
struct ComputerCodingSections: View {
    @Bindable var store: MacStore
    @State private var confirmingOff = false
    private enum Change { case plan(Bool), search(Bool), restart }

    /// What is being asked about.
    @State private var asked = Change.restart
    @State private var confirmingRestart = false

    private var computer: ComputerState { store.computer }
    private var coding: ComputerCoding { store.computer.coding }
    private var actions: (any ComputerActions)? { store.computerActions }

    var body: some View {
        agents
        if !coding.engines.isEmpty { engines }
        // Tools run through the pairing with coding agents.
        if computer.codingAgents { tools }
    }

    // MARK: Coding tools

    private var tools: some View {
        Section {
            ForEach(coding.tools, id: \.rowID) { tool in toolRow(tool) }
            if coding.tools.contains(where: \.byDefault) { path }
        } header: {
            Text(L("Coding tools"))
        } footer: {
            Text(L("Open a tool in Terminal, already set up to use Cerea. A tool opened this way asks for approval itself, with its own rules."))
        }
    }

    private func toolRow(_ tool: ComputerCoding.Tool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tool.name).textFont(13, .medium)
                    .foregroundStyle(tool.installed ? Color.ink : Color.inkFaint)
                if !tool.installed {
                    Text(L("Not installed")).textFont(11).foregroundStyle(Color.inkFaint)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if tool.installed || tool.byDefault {
                // The words are beside the switch: a form's toggle would push them to the far side.
                Text(L("Always use Cerea")).textFont(11).accessibilityHidden(true)
                Toggle(L("Always use Cerea"), isOn: Binding(get: { tool.byDefault },
                                                            set: { actions?.setToolDefault(tool.id, $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .accessibilityLabel(L("Always use Cerea for \(tool.name)"))
                    .disabled(computer.busy)
            }
            Button(L("Open…")) { open(tool) }.buttonStyle(AppButtonStyle())
                .accessibilityLabel(L("Open \(tool.name) in Terminal"))
                .disabled(!tool.installed)
        }
    }

    private var path: some View {
        let line = "export PATH=\"\(coding.shimDirectory):$PATH\""
        return VStack(alignment: .leading, spacing: 6) {
            note(L("To finish, add this line to your shell profile, such as ~/.zshrc. It puts Cerea's commands first."))
            Text(verbatim: line).textFont(11, design: .monospaced).textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            CopyButton(text: line, label: L("Copy the line"), showsTitle: true)
        }
    }

    private func open(_ tool: ComputerCoding.Tool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L("Choose the folder to open \(tool.name) in.")
        panel.prompt = L("Open")
        let target = store.computerActions
        let id = tool.id
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                if let url = panel.url { target?.launchTool(id, folder: url.path) }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    // MARK: Engines

    private var engines: some View {
        Section {
            ForEach(coding.engines, id: \.rowID) { engine in engineRow(engine) }
        } header: {
            Text(L("Coding engines"))
        } footer: {
            Text(L("Cerea installs goose and Vibe, at the versions this app works with. Vibe also needs the program uv."))
        }
    }

    private func engineRow(_ engine: ComputerCoding.Engine) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: engine.name).textFont(13, .medium)
                if let line = engine.working {
                    Text(verbatim: line.isEmpty ? L("Installing…") : ComputerWords.plain(line))
                        .textFont(11).foregroundStyle(Color.inkMuted).lineLimit(2).truncationMode(.middle)
                } else if let note = engine.note {
                    Text(verbatim: ComputerWords.plain(note)).textFont(11).foregroundStyle(Color.inkMuted).lineLimit(2)
                } else if let path = engine.elsewhere {
                    Text(L("Cerea needs its own copy. The one at \((path as NSString).abbreviatingWithTildeInPath) is not used here, and stays as it is."))
                        .textFont(11).foregroundStyle(Color.inkMuted).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(engine.installed ? L("Installed") : L("Not installed"))
                        .textFont(11).foregroundStyle(engine.installed ? Color.inkMuted : Color.inkFaint)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if engine.working != nil {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                // While coding agents are switched on, their Cancel stops it.
                if coding.switching == nil {
                    Button(L("Stop")) { actions?.stopEngineInstall() }.buttonStyle(AppButtonStyle())
                        .accessibilityLabel(L("Stop installing \(engine.name)"))
                }
            } else if engine.installable {
                Button(engine.installed ? L("Update") : L("Install")) { actions?.installEngine(engine.id) }
                    .buttonStyle(AppButtonStyle())
                    .accessibilityLabel(engine.installed ? L("Update \(engine.name)") : L("Install \(engine.name)"))
                    .disabled(coding.switching != nil || coding.engines.contains { $0.working != nil })
            } else if !engine.installed {
                Link(L("How to Install It"), destination: ComputerLinks.opencode).textFont(12)
            }
        }
    }

    // MARK: Coding agents

    private var agents: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) { state }
                .frame(maxWidth: .infinity, alignment: .leading)
        } header: {
            Text(L("Coding agents"))
        }
        .sheet(isPresented: Binding(get: { store.computerAgentsForm != nil },
                                    set: { if !$0 { store.computerAgentsForm = nil } })) {
            ComputerAgentsSheet(store: store)
        }
        .confirmationDialog(L("Turn off coding agents on this Mac?"), isPresented: $confirmingOff) {
            Button(L("Turn Off"), role: .destructive) { actions?.disableAgents() }
        } message: {
            Text(L("Cerea connects this Mac again without coding agents. You sign in once in your browser. Folders and connectors stay as they are. Agent sessions can't be continued until you turn coding agents on again."))
        }
        .confirmationDialog(L("Restart this Mac's connection?"), isPresented: $confirmingRestart) {
            Button(L("Restart")) { restartConfirmed() }
        } message: {
            Text(L("Agent sessions running on this Mac are interrupted."))
        }
    }

    // MARK: The user's own Mistral plan

    private var runningNow: Bool {
        switch computer.phase {
        case .connected(.running), .connected(.starting): true
        default: false
        }
    }

    private var heldElsewhere: Bool {
        if case .connected(.heldByAnother) = computer.phase { return true }
        return false
    }

    /// Makes a change that restarts the connection; asked first while it runs.
    private func ask(_ change: Change) {
        asked = change
        if runningNow { confirmingRestart = true } else { restartConfirmed() }
    }

    private func restartConfirmed() {
        switch asked {
        case .plan(let on): actions?.setOwnPlan(on)
        case .search(let on): actions?.setVibeSearch(on)
        case .restart: actions?.restartConnection()
        }
    }

    @ViewBuilder private func ownPlan(_ on: Bool) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { ask(.plan($0)) })) {
            Text(L("Use my own Mistral plan")).textFont(13)
        }
        .disabled(computer.busy && !computer.confirming || heldElsewhere)
        note(ComputerWords.ownPlan)
        if on {
            noSearch(Binding(get: { coding.options.noVibeSearch }, set: { ask(.search(!$0)) }))
                .disabled(computer.busy && !computer.confirming || heldElsewhere)
        }
        if heldElsewhere {
            note(L("Another app runs this connection. Stop it first, then change this."))
        } else {
            note(L("Changing this restarts the connection, which interrupts agent sessions running on this Mac."))
        }
        if coding.planIncomplete && runningNow {
            status(L("The change isn't complete"), symbol: "exclamationmark.circle.fill", color: .warn)
            note(on ? L("The server's models couldn't be fetched when the connection restarted, so Vibe still has its old settings. Press Restart when your server answers.")
                    : L("The server's models couldn't be fetched when the connection restarted, so Vibe still has its old settings and may still spend on your Mistral account. Press Restart when your server answers."))
            restartButton
        }
        if on { mistralSignIn }
    }

    @ViewBuilder private var mistralSignIn: some View {
        switch coding.mistral {
        case .found:
            status(L("Vibe is signed in to Mistral on this Mac."), symbol: "checkmark.circle.fill", color: .ok)
        case .notFound:
            status(L("Vibe isn't signed in to Mistral on this Mac."), symbol: "exclamationmark.circle.fill", color: .warn)
            signInButton
        case .unknown:
            note(L("Cerea can't tell whether Vibe is signed in to Mistral. To sign in, press Sign In to Mistral…, finish in Terminal, then restart the connection."))
            signInButton
            // One Restart button: an incomplete change has its own.
            if runningNow && !coding.planIncomplete && !coding.restartForSignIn { restartButton }
        }
        if coding.restartForSignIn {
            note(L("Restart the connection so that Vibe sees the new sign-in."))
            if !coding.planIncomplete { restartButton }
        }
    }

    @ViewBuilder private var signInButton: some View {
        if coding.canSignIn {
            Button(L("Sign In to Mistral…")) { actions?.signInToMistral() }.buttonStyle(AppButtonStyle())
        } else {
            note(L("Install Vibe under Coding engines to sign in."))
        }
    }

    private var restartButton: some View {
        Button(L("Restart")) { ask(.restart) }.buttonStyle(AppButtonStyle())
            .accessibilityLabel(L("Restart this Mac's connection"))
            .disabled(computer.busy && !computer.confirming)
    }

    private var installing: Bool { coding.engines.contains { $0.working != nil } }

    @ViewBuilder private var state: some View {
        if let name = coding.signInFirst, coding.switching == nil {
            note(L("The last change was not for your account. Sign in to Cerea in your browser as \(name) first."))
            Button(L("I'm Signed In There")) { actions?.confirmBrowserSignIn() }.buttonStyle(AppButtonStyle())
        }
        if let switching = coding.switching {
            progress(switching)
        } else if computer.codingAgents {
            confirmation
            if let plan = coding.ownPlan { ownPlan(plan) }
            if coding.changeable {
                Button(L("Turn Off…")) { confirmingOff = true }.buttonStyle(AppButtonStyle())
                    .disabled(computer.busy && !computer.confirming || coding.signInFirst != nil)
            } else {
                note(L("Another app made this connection, so change coding agents there."))
            }
        } else if coding.allowed == false {
            note(L("Coding agents aren't available for your account."))
        } else if !coding.changeable {
            note(L("Another app made this connection. To run coding agents from here, disconnect, then connect this Mac again."))
        } else {
            note(L("Off. When they are on, Cerea can run coding agents on this Mac, in the folders you choose."))
            Button(L("Turn On…")) { store.computerAgentsForm = coding.options }.buttonStyle(AppButtonStyle())
                .disabled(computer.busy || coding.allowed != true || installing || coding.signInFirst != nil)
            if installing { note(L("You can turn them on when the engine is installed.")) }
        }
    }

    @ViewBuilder private func progress(_ switching: ComputerCoding.Switching) -> some View {
        switch switching {
        case .installing(let engine, let line):
            waiting(L("Installing \(ComputerCoding.name(engine))…"))
            if !line.isEmpty { note(ComputerWords.plain(line)) }
            cancel
        case .signingIn:
            waiting(L("Waiting for your browser"))
            note(L("Finish signing in there, then come back here."))
            cancel
        case .finishing:
            waiting(L("Connecting this Mac again…"))
        }
    }

    private var cancel: some View {
        Button(L("Cancel")) { actions?.cancelAgents() }.buttonStyle(AppButtonStyle())
    }

    @ViewBuilder private var confirmation: some View {
        switch coding.confirmation {
        case .unknown:
            status(L("On"), symbol: "hourglass", color: .inkMuted)
            note(L("Waiting for your server to say whether this Mac is confirmed."))
        case .waiting:
            status(L("Waiting for your confirmation"), symbol: "exclamationmark.circle.fill", color: .warn)
            note(L("Agents can't use this Mac until you confirm it in the web interface. Its folders and connectors wait too."))
            openWeb(L("Confirm in the Browser"), kind: .primary)
        case .confirmed:
            status(L("On, and confirmed"), symbol: "checkmark.circle.fill", color: .ok)
        case .switchedOff:
            status(L("Switched off on your server"), symbol: "pause.circle.fill", color: .warn)
            note(L("Coding agents were switched off for this Mac in the web interface. Switch them on there, under Computers."))
            openWeb(L("Open in the Browser"), kind: .plain)
        }
    }

    @ViewBuilder private func openWeb(_ title: String, kind: AppButtonStyle.Kind) -> some View {
        if let url = coding.confirmationURL {
            Button(title) { NSWorkspace.shared.open(url) }.buttonStyle(AppButtonStyle(kind: kind))
        }
    }

    private func status(_ words: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).textFont(13).foregroundStyle(color).accessibilityHidden(true)
            Text(verbatim: words).textFont(13, .medium)
        }
    }

    private func waiting(_ words: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(verbatim: words).textFont(13, .medium)
        }
    }

    private func note(_ words: String) -> some View {
        Text(verbatim: words).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What coding agents may do on this Mac, chosen before they are switched on.
@MainActor
struct ComputerAgentsSheet: View {
    @Bindable var store: MacStore

    private var coding: ComputerCoding { store.computer.coding }
    private var options: ComputerCoding.Options { store.computerAgentsForm ?? ComputerCoding.Options() }

    private func value<T>(_ path: WritableKeyPath<ComputerCoding.Options, T>) -> Binding<T> {
        Binding(get: { options[keyPath: path] }, set: { store.computerAgentsForm?[keyPath: path] = $0 })
    }

    /// opencode can't be installed from here, so it has to be there.
    private var engineMissing: Bool {
        options.engine == "opencode" && coding.engines.first { $0.id == "opencode" }?.installed == false
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                engine
                providers
                billing
                permissions
                folders
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button(L("Cancel")) { store.computerAgentsForm = nil }.buttonStyle(AppButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L("Turn On")) {
                    let chosen = options
                    store.computerAgentsForm = nil
                    store.computerActions?.enableAgents(chosen)
                }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!options.isComplete || engineMissing || coding.engines.contains { $0.working != nil })
            }
            .padding(14)
        }
        .frame(width: 520, height: 540)
    }

    private var engine: some View {
        Section {
            Picker(L("Engine"), selection: Binding(get: { options.engine },
                                                   set: { store.computerAgentsForm?.choose(engine: $0) })) {
                ForEach(ComputerCoding.engineIDs, id: \.self) { Text(verbatim: ComputerCoding.name($0)).tag($0) }
            }
            if engineMissing {
                HStack {
                    Text(L("opencode is not installed on this Mac.")).textFont(12).foregroundStyle(Color.warn)
                    Spacer()
                    Link(L("How to Install It"), destination: ComputerLinks.opencode).textFont(12)
                }
            } else if coding.engines.first(where: { $0.id == options.engine })?.installed == false {
                note(L("It is installed first. This can take a few minutes."))
            }
        } footer: {
            Text(L("The program that does the coding."))
        }
    }

    /// Vibe has one switch for its own plan; goose has no providers of its own to keep.
    private var providers: some View {
        Section {
            switch options.engine {
            case "vibe":
                Toggle(L("Use my own Mistral plan"), isOn: value(\.ownProviders))
                note(ComputerWords.ownPlan)
                if options.ownProviders { noSearch(value(\.noVibeSearch)) }
            case "opencode":
                Toggle(L("Keep opencode's own providers"), isOn: value(\.ownProviders))
                    .disabled(options.projectConfig)
                note(L("opencode's built-in providers stay available beside your server's models, and their models are listed too. Your server doesn't bill or track them. Not together with a project's own opencode setup."))
                freeModels
            default:
                freeModels
            }
        } header: {
            Text(L("Models"))
        }
    }

    @ViewBuilder private var freeModels: some View {
        Toggle(L("Allow free models"), isOn: value(\.freeModels))
        note(L("Models from providers other than your server's can be used, so spending may fall outside the account this Mac is connected with."))
    }

    private var billing: some View {
        Section {
            Picker(L("Who pays"), selection: Binding(
                get: { if case .group = options.billing { true } else { false } },
                set: { store.computerAgentsForm?.billing = $0 ? .group("") : .defaultGroup })) {
                Text(L("My default group")).tag(false)
                Text(L("Another group")).tag(true)
            }
            if case .group(let name) = options.billing {
                TextField(L("Group name"), text: Binding(get: { name },
                                                          set: { store.computerAgentsForm?.billing = .group($0) }))
            }
        }
    }

    private var permissions: some View {
        Section(L("What this Mac allows")) {
            Toggle(L("Terminals: open a shell on this Mac from Cerea"), isOn: value(\.terminals))
            Toggle(L("Browse files"), isOn: value(\.files))
            Toggle(L("Save files from the file browser"), isOn: value(\.saveFiles))
                .disabled(!options.files)
            Toggle(L("Use a project's own opencode setup, which can run programs"), isOn: value(\.projectConfig))
                .disabled(options.engine != "opencode" || options.ownProviders)
        }
    }

    private var folders: some View {
        Section {
            Picker(L("Folders agents may open"), selection: value(\.anyFolder)) {
                Text(L("Only these folders")).tag(false)
                Text(L("Any folder on this Mac")).tag(true)
            }
            .pickerStyle(.radioGroup)
            if !options.anyFolder {
                ForEach(options.folders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "folder").textFont(13).foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                        Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath)
                            .textFont(12).lineLimit(1).truncationMode(.middle)
                            .environment(\.layoutDirection, .leftToRight)
                        Spacer()
                        IconButton(symbol: "minus.circle",
                                   label: L("Remove \((folder as NSString).lastPathComponent)")) {
                            store.computerAgentsForm?.folders.removeAll { $0 == folder }
                        }
                    }
                    .help(folder)
                }
                Button(L("Add Folder…")) { chooseFolders() }.buttonStyle(AppButtonStyle())
            }
        } footer: {
            Text(L("Next, you sign in once in your browser and confirm this Mac in the web interface. Chats can also read the folders your agents open."))
        }
    }

    private func note(_ words: String) -> some View {
        Text(verbatim: words).textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = L("Add")
        let store = store
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                for url in panel.urls where store.computerAgentsForm?.folders.contains(url.path) == false {
                    store.computerAgentsForm?.folders.append(url.path)
                }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }
}

/// Under "Use my own Mistral plan", as in the web's pairing dialog.
@MainActor
private func noSearch(_ off: Binding<Bool>) -> some View {
    Toggle(isOn: off) { Text(L("Disable Vibe's web search")).textFont(12) }
        .toggleStyle(.checkbox)
        .padding(.leading, 20)
}

// An engine and a tool of the same name are two rows of one form. With the same identity for both,
// the form takes one row for another's footer.
private extension ComputerCoding.Engine { var rowID: String { "engine " + id } }
private extension ComputerCoding.Tool { var rowID: String { "tool " + id } }

/// Pages outside the app.
enum ComputerLinks {
    static let opencode = URL(string: "https://opencode.ai/docs/#install") ?? URL(fileURLWithPath: "/")
}
