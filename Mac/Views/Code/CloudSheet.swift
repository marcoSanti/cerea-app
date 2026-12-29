import CereaCore
import SwiftUI

/// The user's computers in the cloud: make one, start and stop it, name it, delete it.
struct CloudSheet: View {
    let store: MacStore
    let context: PageContext
    @State private var name = ""
    @State private var renaming: CodeCloudEnvironment?
    @State private var newName = ""
    @State private var deleting: CodeCloudEnvironment?

    private var model: CloudModel { store.code.model(context, "cloud") { CloudModel($0) } }

    var body: some View {
        let model = model
        CodeSheetFrame(title: L("Cloud Environments"), width: 520) {
            CodeStates(phase: model.phase, retry: { Task { await model.load() } }) { content(model) }
        } buttons: {
            Button(L("Done")) { store.code.sheet = nil }.keyboardShortcut(.cancelAction)
        }
        .task { await model.watch() }
        .alert(L("Name of this cloud environment"),
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { environment in
            TextField(L("Name"), text: $newName)
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Save")) { let name = newName; Task { await model.rename(environment.id, to: name) } }
        }
        .confirmationDialog(L("Delete this cloud environment and everything in it?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { environment in
            Button(L("Delete"), role: .destructive) { Task { await model.delete(environment.id) } }
        } message: { _ in
            Text(L("Its files cannot be recovered."))
        }
    }

    @ViewBuilder private func content(_ model: CloudModel) -> some View {
        if !model.enabled {
            Text(L("Cloud environments are not available to you on this server.")).textFont(12)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            if model.signInAgain {
                HStack {
                    Text(L("A cloud environment reaches the models through your sign-in, and yours has run out."))
                        .textFont(12).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Sign In on the Web")) { store.actions.openAgentsOnTheWeb() }
                }
                .padding(8).background(Color.warn.opacity(0.12))
            }
            if let problem = model.problem { CodeProblemLine(problem: problem) }
            let used = String(model.used), limit = String(model.limit)
            Text(L("You have \(used) of \(limit) cloud environments")).textFont(12).foregroundStyle(Color.inkMuted)
            if model.full {
                Text(L("Delete one to create another.")).textFont(11).foregroundStyle(Color.inkFaint)
            }
            if !model.environments.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.environments) { row(model, $0) }
                    }
                }
                .frame(maxHeight: 280)
            }
            HStack {
                TextField(L("Name (optional)"), text: $name).textFieldStyle(.roundedBorder)
                if model.creating { ProgressView().controlSize(.small) }
                Button(model.creating ? L("Creating…") : L("Create")) {
                    let chosen = name
                    name = ""
                    Task { await model.create(name: chosen) }
                }
                .buttonStyle(AppButtonStyle(kind: .primary)).disabled(!model.canCreate)
            }
            if model.creating {
                // Until the server answers, the list may not have it yet.
                if !model.environments.contains(where: { $0.step != nil }) { CloudSteps(step: .creating) }
                Text(L("This can take some minutes.")).textFont(11).foregroundStyle(Color.inkFaint)
            }
        }
    }

    private func row(_ model: CloudModel, _ environment: CodeCloudEnvironment) -> some View {
        let busy = model.busy[environment.id]
        let settled = environment.settled
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "cloud").foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: PlainText.visible(environment.name)).textFont(13, .medium).lineLimit(1)
                    Text(verbatim: status(environment, busy)).textFont(11).foregroundStyle(Color.inkFaint)
                }
                Spacer(minLength: 4)
                if busy != nil || !settled { ProgressView().controlSize(.small) }
                if environment.canStop {
                    Button(L("Stop")) { Task { await model.stop(environment.id) } }.disabled(busy != nil)
                } else if settled {
                    Button(L("Start")) { Task { await model.start(environment.id) } }
                        .disabled(busy != nil || environment.note != nil)
                }
                Menu {
                    Button(L("Rename…")) { newName = environment.name; renaming = environment }
                    if environment.state == "ready" {
                        Button(L("Restart (keeps its files)")) { Task { await model.restart(environment.id) } }
                            .disabled(environment.note != nil)
                    }
                    Button(L("Delete…"), role: .destructive) { deleting = environment }
                        .disabled(!environment.canDelete)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                .disabled(busy != nil)
                .accessibilityLabel(L("Actions for \(PlainText.visible(environment.name))"))
            }
            if let step = environment.step { CloudSteps(step: step) }
            if let error = environment.error, !error.isEmpty {
                Text(verbatim: PlainText.visible(error)).textFont(11).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let note = environment.note {
                Text(note == "admin_off" ? L("Turned off by your administrator. It stays stopped; you can delete it.")
                     : L("Cloud environments are not available on this server. This one stays stopped; you can delete it."))
                    .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            if environment.state == "ready" && environment.machine?.restartImage?.differsFromRunning == true {
                Text(L("A different environment image is set up. Restarting uses it; its files stay.")).textFont(11)
                    .foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            if let figures = figures(environment) {
                Text(verbatim: figures).textFont(10).foregroundStyle(Color.inkFaint)
            }
        }
        .padding(10).card(radius: Radius.md)
    }

    private func status(_ environment: CodeCloudEnvironment, _ busy: CloudModel.Action?) -> String {
        switch busy {
        case .starting: return L("Starting…")
        case .stopping: return L("Stopping…")
        case .restarting: return L("Restarting…")
        case .deleting: return L("Deleting…")
        case .renaming, nil: break
        }
        if environment.creating == true { return L("Creating…") }
        switch environment.state {
        case "ready": return L("Running")
        case "starting": return L("Starting")
        case "stopping": return L("Stopping…")
        case "stopped": return environment.stopped == "idle" ? L("Stopped after being idle") : L("Stopped")
        case "failed": return L("Did not start")
        default: return PlainText.visible(environment.state)
        }
    }

    private func figures(_ environment: CodeCloudEnvironment) -> String? {
        var parts: [String] = []
        if let memory = environment.machine?.limits?.memoryMb {
            let gigabytes = String(format: "%.0f", memory / 1024)
            parts.append(L("Memory \(gigabytes) GB"))
        }
        if let cpus = environment.machine?.limits?.cpus {
            let count = String(format: "%g", cpus)
            parts.append(L("CPUs: \(count)"))
        }
        if let used = environment.machine?.diskMb {
            let disk = String(format: "%.1f", used / 1024)
            parts.append(L("Disk \(disk) GB used"))
        }
        if let minutes = environment.machine?.idleStopMinutes, minutes > 0 {
            let count = String(Int(minutes))
            parts.append(L("Stops after \(count) idle minutes"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Creating, starting, connecting, ready: the steps done are ticked, the current one is named in bold.
private struct CloudSteps: View {
    let step: CloudStep

    var body: some View {
        HStack(spacing: 10) {
            ForEach(CloudStep.allCases, id: \.rawValue) { one in
                HStack(spacing: 4) {
                    Image(systemName: one.rawValue < step.rawValue ? "checkmark.circle.fill"
                          : one == step ? "circle.inset.filled" : "circle")
                        .textFont(10)
                        .foregroundStyle(one.rawValue <= step.rawValue ? Color.inkMuted : Color.inkFaint)
                        .accessibilityHidden(true)
                    Text(name(one)).textFont(11, one == step ? .semibold : .regular)
                        .foregroundStyle(one == step ? Color.ink : Color.inkFaint)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Step \(step.rawValue + 1) of \(CloudStep.allCases.count): \(name(step))"))
    }

    private func name(_ step: CloudStep) -> String {
        switch step {
        case .creating: L("Creating")
        case .starting: L("Starting")
        case .pairing: L("Connecting")
        case .ready: L("Ready")
        }
    }
}
