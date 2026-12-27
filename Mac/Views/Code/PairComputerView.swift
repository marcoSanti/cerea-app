import CereaCore
import AppKit
import SwiftUI

/// A command to copy to a terminal elsewhere.
struct CommandBox: View {
    var title: String? = nil
    let text: String
    /// Said by the copy button.
    let what: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title { Text(verbatim: title).textFont(11).foregroundStyle(Color.inkMuted) }
            HStack(alignment: .top, spacing: 6) {
                Text(verbatim: text).textFont(11, design: .monospaced).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help(L("Copy")).accessibilityLabel(L("Copy the command: \(what)"))
            }
            .padding(8)
            .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        }
    }
}

/// Adds a computer for coding agents: the commands to run there, with the options of the web
/// interface, and how to keep it running. The computer is approved in the web interface.
struct PairComputerView: View {
    let store: MacStore
    let server: URL
    let close: () -> Void
    @State private var choices = AgentEnrollment()
    @State private var advancedShown = false
    @State private var downloadShown = false
    @State private var linux = false

    private var address: String { server.absoluteString }

    private var waiting: [AgentComputer] { store.agents.computers.filter { $0.status == .unconfirmed } }

    var body: some View {
        CodeSheetFrame(title: L("Pair a Computer"), width: 560) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("Run these on the computer your coding agents run on, then confirm it."))
                        .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                    install
                    options
                    arrived
                    keep
                    Text(L("This Mac is connected from Settings, under This Computer."))
                        .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(height: 480)
        } buttons: {
            Button(L("Close"), action: close).keyboardShortcut(.cancelAction)
        }
        // A computer that checks in is shown without asking for it.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { store.agentsActions?.readComputers() }
            }
        }
    }

    private var install: some View {
        VStack(alignment: .leading, spacing: 6) {
            CommandBox(title: L("Install, enroll and run"), text: choices.command(server: address),
                       what: L("Install, enroll and run"))
            Text(L("“enroll” signs the computer into your account. “run” starts the agent, which connects from there and appears below."))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(L("Download manually"), isExpanded: $downloadShown) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(AgentEnrollment.downloads, id: \.self) { download($0) }
                }
                .padding(.top, 4)
            }
            .textFont(11)
        }
    }

    private func download(_ name: String) -> some View {
        Button(name) {
            if let url = URL(string: AgentEnrollment.download(name, server: address)) { store.actions.openLink(url) }
        }
        .buttonStyle(.link).textFont(11)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Options for this computer")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
            option(L("Use a project's own opencode setup"),
                   L("Off (recommended): a project's own opencode settings, extensions and instructions are ignored. On: code that came with the project can run as soon as a session starts there."),
                   $choices.allowProjectConfig, risky: true)
                .disabled(choices.keepsOwnProviders)
            if choices.engine == .opencode {
                option(L("Install opencode"), L("For a computer that does not have it yet."), $choices.installOpencode)
            }
            DisclosureGroup(isExpanded: $advancedShown) { advanced.padding(.top, 8) } label: {
                Text(verbatim: advancedTitle).textFont(12)
            }
        }
    }

    private var advancedTitle: String {
        let changed = String(choices.advancedChanged)
        return choices.advancedChanged == 0 ? L("Advanced") : L("Advanced (\(changed) changed)")
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Coding engine"), selection: $choices.engine) {
                Text(verbatim: "opencode").tag(AgentEnrollment.Engine.opencode)
                Text(verbatim: "goose").tag(AgentEnrollment.Engine.goose)
                Text(verbatim: "Mistral Vibe").tag(AgentEnrollment.Engine.vibe)
            }
            .fixedSize()
            billingAndTerminals
            agentOptions
            fileOptions
        }
    }

    @ViewBuilder private var billingAndTerminals: some View {
        option(L("Bill to my default group"),
               L("Follows the group you pick in the console, instead of one fixed group for this computer."),
               $choices.billToDefault)
        option(L("Terminals"),
               L("A real shell on this computer: anyone who controls your session can run commands as you, with no permission rule in the way."),
               $choices.allowTerminal, risky: true)
        if choices.allowTerminal {
            Stepper(value: $choices.maxTerminals, in: 1...64) {
                let most = String(choices.maxTerminals)
                Text(L("At most \(most) terminals open at once")).textFont(12)
            }
            .padding(.leading, 20).fixedSize()
        }
    }

    @ViewBuilder private var agentOptions: some View {
        option(L("Slash commands that run shell"),
               L("A slash command may run a shell snippet from the project before any permission is asked."),
               $choices.allowCommandShell, risky: true)
        option(L("Background subagents"), L("A task can keep running after its turn ends."),
               $choices.allowBackgroundSubagents)
        option(L("No agent tools"),
               L("Sessions cannot find, read, start or message each other, or manage your schedules."),
               $choices.noAgentTools)
        if choices.engine != .goose {
            option(L("Keep the engine's own providers"),
                   // An older server's galopin lists them only with a flag that is gone.
                   choices.engine == .opencode && (store.pages?.revision ?? 0) >= 6
                       ? L("Leaves opencode's built-in providers enabled beside the server's models, its free models included.")
                       : L("Leaves the coding engine's built-in providers enabled beside the server's models."),
                   $choices.allowOpencodeProvider)
                .disabled(choices.allowProjectConfig)
        }
        // The galopin of an older server doesn't know the flag.
        if choices.engine == .vibe, choices.allowOpencodeProvider, (store.pages?.revision ?? 0) >= 6 {
            option(L("Disable Vibe's web search"),
                   L("Vibe does not search the web with your Mistral account."), $choices.noVibeSearch)
                .padding(.leading, 20)
        }
    }

    @ViewBuilder private var fileOptions: some View {
        lines(L("Workspace folders"),
              L("Only these folders, and what is below them, can be opened; with none listed, any can. One a line."),
              $choices.workspaceRoots)
        option(L("No file explorer"), L("This computer's workspace files are not shown in Cerea."), $choices.noFiles)
        if !choices.noFiles {
            option(L("Edit files from Cerea"), L("Text files can be opened and saved in the file browser."),
                   $choices.allowFileWrite)
        }
        lines(L("Hide files"),
              L("Files matching these patterns are hidden too, besides the built-in list of secrets. One a line."),
              $choices.fileDeny)
        option(L("Drop the built-in secret list"),
               L("Stops hiding .env files and private keys in the explorer."), $choices.noDefaultFileDeny, risky: true)
    }

    private func option(_ title: String, _ text: String, _ on: Binding<Bool>, risky: Bool = false) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if risky { Image(systemName: "exclamationmark.triangle").textFont(10).accessibilityLabel(L("Warning")) }
                    Text(verbatim: title).textFont(12, .medium)
                }
                .foregroundStyle(risky ? Color.warn : Color.ink)
                Text(verbatim: text).textFont(11).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func lines(_ title: String, _ help: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).textFont(12, .medium)
            Text(verbatim: help).textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            ResourceTextArea(label: title, text: text, height: 52, monospaced: true)
        }
    }

    private var arrived: some View {
        VStack(alignment: .leading, spacing: 6) {
            if waiting.isEmpty {
                Text(L("A computer that checks in shows here.")).textFont(12).foregroundStyle(Color.inkMuted)
            }
            ForEach(waiting) { computer in
                HStack(spacing: 8) {
                    Image(systemName: "laptopcomputer").foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                    Text(verbatim: computer.name).textFont(12, .medium).lineLimit(1)
                    ResourceTag(text: L("Waiting for your approval"), color: .warn)
                    Spacer(minLength: 8)
                    Button(L("Approve on the Web…")) { store.actions.openAgentsOnTheWeb() }.controlSize(.small)
                }
            }
        }
    }

    private var keep: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Keep it running")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("Once the computer is confirmed, run this once. It starts galopin when you log in and restarts it if it stops."))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            Picker(L("Operating system"), selection: $linux) {
                Text(verbatim: "macOS").tag(false)
                Text(verbatim: "Linux").tag(true)
            }
            .pickerStyle(.segmented).fixedSize()
            CommandBox(text: AgentEnrollment.keepRunning, what: L("Keep it running"))
            CommandBox(title: L("To undo it"), text: AgentEnrollment.stopKeeping, what: L("To undo it"))
            if linux {
                CommandBox(title: L("On a server that runs with nobody logged in, also once (it may need sudo)"),
                           text: AgentEnrollment.linger, what: L("Keep running with nobody logged in"))
            } else {
                Text(L("Its log is \(AgentEnrollment.macLog)")).textFont(11).foregroundStyle(Color.inkMuted)
                    .textSelection(.enabled)
            }
        }
    }
}
