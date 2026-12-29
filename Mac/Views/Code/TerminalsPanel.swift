import CereaCore
import SwiftUI

/// The terminals of one folder. Leaving the panel leaves the shells running.
struct TerminalsPanel: View {
    let store: MacStore
    let context: PageContext
    let computer: AgentComputer
    let folderID: String
    @State private var renaming: CodeTerminal?
    @State private var name = ""
    @State private var ending: CodeTerminal?

    private var model: TerminalsModel {
        let computer = computer.id, folder = folderID
        return store.code.model(context, "terminals/" + computer + "/" + folder) {
            TerminalsModel($0, computer: computer, folder: folder)
        }
    }

    var body: some View {
        let model = model
        CodeStates(phase: model.phase, retry: { Task { await model.load() } }) {
            VStack(spacing: 0) {
                bar(model)
                Divider()
                if let problem = model.problem { CodeProblemLine(problem: problem).padding(8) }
                if let terminal = model.terminals.first(where: { $0.id == model.current }) {
                    TerminalPane(store: store, connection: model.connection(terminal.id), remove: { Task { await model.end(terminal.id) } })
                        .id(terminal.id)
                } else {
                    PlaceholderView(symbol: "terminal", title: L("No terminal"),
                                    detail: L("A terminal is a shell on the computer, in this folder."),
                                    button: L("New Terminal")) { Task { await model.open() } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: computer.id + "/" + folderID) { await model.load() }
        .onDisappear { model.disconnect() }
        .alert(L("Rename Terminal"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { terminal in
            TextField(L("Name"), text: $name)
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Rename")) { let new = name; Task { await model.rename(terminal.id, to: new) } }
        }
        .confirmationDialog(L("End this terminal?"),
                            isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                            presenting: ending) { terminal in
            Button(L("End Terminal"), role: .destructive) { Task { await model.end(terminal.id) } }
        } message: { _ in
            Text(L("The shell and what runs in it are stopped."))
        }
    }

    private func bar(_ model: TerminalsModel) -> some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.terminals) { terminal in
                        Button { model.current = terminal.id } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: PlainText.visible(terminal.name)).textFont(12).lineLimit(1)
                                if terminal.state == "exited" {
                                    Text(L("ended")).textFont(10).foregroundStyle(Color.inkFaint)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        .buttonStyle(RowButtonStyle(selected: model.current == terminal.id))
                        .contextMenu {
                            Button(L("Rename…")) { name = terminal.name; renaming = terminal }
                            Button(terminal.state == "exited" ? L("Remove") : L("End Terminal…"), role: .destructive) {
                                if terminal.state == "exited" { Task { await model.end(terminal.id) } }
                                else { ending = terminal }
                            }
                        }
                    }
                }
            }
            if model.busy { ProgressView().controlSize(.small) }
            IconButton(symbol: "plus", label: L("New Terminal"), size: 12) { Task { await model.open() } }
            if let terminal = model.terminals.first(where: { $0.id == model.current }) {
                Menu {
                    Button(L("Rename…")) { name = terminal.name; renaming = terminal }
                    Button(L("End Terminal…"), role: .destructive) { ending = terminal }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L("Terminal actions"))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

private struct TerminalPane: View {
    let store: MacStore
    let connection: TerminalConnection
    let remove: () -> Void
    @State private var link: ExternalLink? = nil

    var body: some View {
        VStack(spacing: 0) {
            status
            if connection.gap {
                line(L("Some output was missed. The screen can be off until the program draws again."))
            }
            TerminalView(connection: connection, version: connection.version, ask: { $link.ask($0) })
        }
        .modifier(LinkQuestion(link: $link, open: store.actions.openLink))
        .onAppear { connection.connect() }
        .onDisappear { connection.close() }
    }

    @ViewBuilder private var status: some View {
        switch connection.state {
        case .idle, .live: EmptyView()
        case .connecting: line(L("Connecting…"))
        case .computerOffline: line(L("The computer is not reachable. What you type now is lost."))
        case .exited(let code):
            let number = String(code)
            HStack {
                Text(L("The shell ended with code \(number).")).textFont(12)
                Spacer()
                Button(L("Remove"), action: remove).buttonStyle(AppButtonStyle())
            }
            .padding(8).background(Color.sunken)
        case .gone:
            HStack {
                Text(L("This terminal is gone. The computer may have restarted the program that ran it."))
                    .textFont(12).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L("Remove"), action: remove).buttonStyle(AppButtonStyle())
            }
            .padding(8).background(Color.sunken)
        case .failed(let why):
            HStack {
                Text(words(why)).textFont(12).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L("Reconnect")) { connection.close(); connection.connect() }.buttonStyle(AppButtonStyle())
            }
            .padding(8).background(Color.warn.opacity(0.12))
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).textFont(11).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.sunken)
    }

    private func words(_ why: TerminalConnection.Failure) -> String {
        switch why {
        case .signIn: L("Sign in again to use terminals.")
        case .limit: L("Too many terminals are open. Close one and try again.")
        case .refused: L("The connection was refused.")
        case .problem(let problem): LiveMapping.words(problem)
        }
    }
}
