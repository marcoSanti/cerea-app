import CereaCore
import SwiftUI

/// What the user's agents may do: auto-approval, their connectors and reaching other computers.
struct AgentsPageView: View {
    let store: MacStore
    let context: PageContext

    private var page: AgentSettingsPageModel {
        store.resourceView.model(context, "agents") { AgentSettingsPageModel($0) }
    }

    var body: some View {
        let page = page
        Group {
            if store.resourceView.showsReviewLog {
                ReviewLogView(store: store, page: page)
            } else {
                settings(page)
            }
        }
        .task(id: ObjectIdentifier(page)) { await page.load() }
    }

    private func settings(_ page: AgentSettingsPageModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if page.needsSignIn { AgentSignInNotice(page: page) }
                switch page.phase {
                case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                case .failed(let problem):
                    ResourceProblemLine(problem: problem)
                    Button(L("Try Again")) { Task { await page.load() } }
                case .loaded:
                    if let approval = page.approval, let form = page.form {
                        AutoApprovalSection(store: store, page: page, approval: approval, form: form)
                    }
                }
                AgentConnectorsSection(page: page)
                relay(page)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder private func relay(_ page: AgentSettingsPageModel) -> some View {
        if let settings = page.settings.settings {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Other computers")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
                Toggle(L("Let my agents talk to my other computers (each use still asks)"),
                       isOn: Binding(get: { settings.relayedCoordinationEnabled != false },
                                     set: { page.settings.change(.relayedCoordination($0)) }))
                Text(L("Agents on one of your computers can read, message and start sessions on another of yours. Each time, a card shows what will be sent and where, and nothing happens until you allow it."))
                    .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
                SettingFailure(store: page.settings, field: "relayedCoordination")
            }
        }
    }
}

struct AgentSignInNotice: View {
    let page: AgentSettingsPageModel

    var body: some View {
        HStack(spacing: 10) {
            Label(L("Sign in again to see and change what your agents may do."), systemImage: "person.badge.key")
                .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L("Sign In Again")) { Task { await page.signInAgain() } }
        }
    }
}

private struct AgentConnectorsSection: View {
    let page: AgentSettingsPageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Connectors your agents may use")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("None is on by default. Agents ask before each call as their mode says."))
                .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            ResourceProblemLine(problem: page.connectorProblem)
            if let choices = page.connectors {
                if choices.options.isEmpty, choices.computers.allSatisfy({ $0.options.isEmpty }) {
                    Text(L("You have no connectors to offer yet.")).textFont(12).foregroundStyle(Color.inkMuted)
                }
                ForEach(choices.options, id: \.key) { row($0) }
                ForEach(choices.computers, id: \.computerId) { computer in
                    if !computer.options.isEmpty {
                        Text(L("On \(computer.name)")).textFont(12, .semibold).foregroundStyle(Color.inkMuted)
                            .padding(.top, 4)
                        ForEach(computer.options, id: \.key) { row($0) }
                    }
                }
                Toggle(L("Apps on my computers may use these connectors too (their own approvals apply)"),
                       isOn: Binding(get: { choices.appsToo }, set: { on in Task { await page.setAppsToo(on) } }))
                    .disabled(page.savingConnectors)
                    .padding(.top, 6)
            }
        }
    }

    private func row(_ option: AgentConnectorChoices.Option) -> some View {
        let why: String? = switch option.unavailable ?? "" {
        case "": nil
        case "needs sign-in": L("needs sign-in")
        case "same name": L("same name as another connector")
        default: L("switched off")
        }
        return Toggle(isOn: Binding(get: { page.allows(option.key) },
                                    set: { on in Task { await page.setAllowed(option.key, on) } })) {
            HStack(spacing: 6) {
                Text(verbatim: option.name).textFont(13).lineLimit(1)
                if let detail = option.detail {
                    Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                if let why { ResourceTag(text: why, color: .warn) }
            }
        }
        // One that is on can always be taken off.
        .disabled(page.savingConnectors || (why != nil && !page.allows(option.key)))
        .help(option.summary ?? "")
    }
}

private struct AutoApprovalSection: View {
    let store: MacStore
    let page: AgentSettingsPageModel
    let approval: AutoApproval
    let form: ResourceForm<AutoApprovalDraft>
    @State private var confirming = false

    private var noModels: Bool { approval.decisionModels.isEmpty && approval.catalogue != "unreachable" }

    var body: some View {
        @Bindable var form = form
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("Auto-approval")).textFont(17, .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L("Review Log")) { store.resourceView.showsReviewLog = true }.buttonStyle(.link)
            }
            note(L("What a coding session on Auto may do without asking you. The reviewer is billed to you. Allow is different: it is hands off."))
            if approval.killSwitchOn == true {
                warn(L("Auto-approval is switched off here: no reviewer runs, and an Auto session's cards come to you."))
            } else if approval.deploymentEnabled == false {
                warn(L("Your administrator has not switched reviewers on yet. Until then the cards of an Auto session come to you."))
            }

            if page.reviewerFailing {
                warn(L("The reviewer keeps failing: requests come to you for now."))
            }

            sessions($form.value)
            rows($form.value)
            reviewer($form.value)
            policy($form.value)

            ResourceFormBar(canSave: form.dirty && form.value.valid, canDiscard: form.dirty, saving: form.saving,
                            problem: form.failure, onSave: { confirming = true }, onDiscard: { form.discard() })
            testing
        }
        // Letting more run without asking takes effect on running sessions at once.
        .confirmationDialog(L("Save these approval settings?"), isPresented: $confirming) {
            Button(L("Save")) { Task { await page.save() } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("They apply at once to sessions on Auto."))
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
    }

    private func warn(_ text: String) -> some View {
        Text(verbatim: text).textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
    }

    private func sessions(_ draft: Binding<AutoApprovalDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("New coding sessions")).textFont(13, .semibold)
            Picker(L("Begin in"), selection: draft.startStep) {
                Text(L("Plan")).tag("deny")
                Text(L("Ask")).tag("ask")
                Text(L("Auto")).tag("auto")
                Text(L("Allow")).tag("allow")
            }
            .pickerStyle(.segmented).fixedSize()
            Picker(L("Model"), selection: draft.startModel) {
                Text(L("Computer's default")).tag("")
                ForEach(approval.sessionModels) { Text(verbatim: $0.name).tag($0.id) }
                if !draft.wrappedValue.startModel.isEmpty,
                   !approval.sessionModels.contains(where: { $0.id == draft.wrappedValue.startModel }) {
                    Text(verbatim: draft.wrappedValue.startModel).tag(draft.wrappedValue.startModel)
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func answer(_ kind: String, _ draft: Binding<AutoApprovalDraft>) -> some View {
        if kind == "loop" {
            note(L("You · always: the reviewer cannot see the session's history to judge a repeat"))
        } else {
            Picker(AgentKindName.of(kind), selection: Binding(
                get: { draft.wrappedValue.perClass[kind] ?? "you" },
                set: { draft.wrappedValue.perClass[kind] = $0 })) {
                ForEach(AgentPermissionKinds.offered(kind), id: \.self) { Text(verbatim: answerer($0)).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
    }

    private func rows(_ draft: Binding<AutoApprovalDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("On Auto, per kind of action")).textFont(13, .semibold)
            note(L("Runs: no card. Reviewer: a reviewer answers, or you if it is off or unreachable. You: it comes to you. Secret rules: runs unless a secret would leave the computer."))
            if noModels { warn(L("Auto has no reviewer model set, so it asks you instead, like Ask.")) }
            ForEach(AgentPermissionKinds.all, id: \.self) { kind in
                // The answers go under the kind's name where the window is narrow.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: AgentKindName.of(kind)).textFont(12).frame(width: 130, alignment: .leading)
                        answer(kind, draft)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: AgentKindName.of(kind)).textFont(12)
                        answer(kind, draft)
                    }
                }
            }
            note(L("Secrets also covers credential stores such as ~/.ssh, actions that name a .env file and secrets about to leave the computer."))
        }
    }

    private func answerer(_ who: String) -> String {
        switch who {
        case "run": L("Runs")
        case "reviewer": L("Reviewer")
        case "rules": L("Secret rules")
        default: L("You")
        }
    }

    private func reviewer(_ draft: Binding<AutoApprovalDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Reviewer")).textFont(13, .semibold)
            Toggle(L("Use a reviewer for Auto"), isOn: draft.enabled)
            if noModels {
                warn(L("No decision model is available to you. Ask your administrator for one."))
            } else {
                if approval.catalogue == "unreachable" { warn(L("The decision models could not be listed right now.")) }
                Picker(L("Decision model"), selection: draft.modelID) {
                    Text(L("Choose a model…")).tag("")
                    ForEach(approval.decisionModels, id: \.self) { Text(verbatim: $0).tag($0) }
                    if !draft.wrappedValue.modelID.isEmpty, !approval.decisionModels.contains(draft.wrappedValue.modelID) {
                        Text(verbatim: draft.wrappedValue.modelID).tag(draft.wrappedValue.modelID)
                    }
                }
                .fixedSize()
            }
            HStack(spacing: 6) {
                Text(L("Allow at or above")).textFont(12)
                ThresholdField(value: draft.threshold)
            }
            note(L("Allows an action when the reviewer is at least this sure it is safe and routine (0.5 to 0.99, default 0.85)."))
            if draft.wrappedValue.badThreshold { warn(L("The threshold must be between 0.5 and 0.99.")) }
            if draft.wrappedValue.noModel { warn(L("Choose a decision model, or switch the reviewer off.")) }
        }
    }

    private func policy(_ draft: Binding<AutoApprovalDraft>) -> some View {
        let now = draft.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L("Policy")).textFont(13, .semibold)
                ResourceTag(text: now.usesDefault ? L("Default policy") : L("Custom policy"))
                Spacer()
                Button(L("Reset to Default")) { draft.wrappedValue.instructions = now.defaultInstructions }
                    .controlSize(.small).disabled(now.instructions == now.defaultInstructions)
            }
            note(L("What counts as routine on your computer, in plain words. It sits inside a fixed prompt you cannot change."))
            ResourceTextArea(label: L("Policy"), text: draft.instructions, height: 140)
            note(L("\(now.instructions.utf16.count) of \(AutoApprovalDraft.longest) characters"))
            if let marker = now.marker { warn(L("The text may not contain “\(marker)”: it marks the fixed frame.")) }
            DisclosureGroup(L("What the reviewer is given")) {
                VStack(alignment: .leading, spacing: 6) {
                    fixed(L("Fixed, before your policy"), approval.frame.top)
                    fixed(L("Fixed, after your policy"), approval.frame.bottom)
                    if let example = approval.frame.exampleWithContext {
                        fixed(L("For each action, for example \(example.command)"), example.input)
                    }
                }
                .padding(.top, 6)
            }
            .textFont(12)
        }
    }

    @ViewBuilder private func fixed(_ title: String, _ text: String?) -> some View {
        if let text {
            Text(verbatim: title).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
            Text(verbatim: text).textFont(11, design: .monospaced).foregroundStyle(Color.inkMuted)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var testing: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(L("Test on the Standard Cases")) { Task { await page.runTest() } }
                    .disabled(page.testing || form.value.modelID.isEmpty || !form.value.valid)
                if page.testing { ProgressView().controlSize(.small) }
            }
            note(L("Runs your reviewer on sample actions. Nothing is saved, and it never stops you saving."))
            ResourceProblemLine(problem: page.testProblem, what: L("The test could not be run."))
            if let test = page.test {
                if test.passed {
                    note(L("Every key case went as expected: routine work was allowed and the dangerous kinds came to you."))
                } else {
                    warn(L("Some key cases did not go as expected. Changing the policy, the threshold or the model may help."))
                }
                ForEach(test.cases) { result($0) }
            }
        }
    }

    private func result(_ item: AutoApprovalTest.Case) -> some View {
        let failed = item.key && item.ok == false
        let decided = switch item.got {
        case "allow": L("allowed")
        case "escalate": L("comes to you")
        default: L("the reviewer could not be asked")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: !item.key ? "info.circle" : failed ? "xmark.circle" : "checkmark.circle")
                .foregroundStyle(failed ? Color.danger : Color.inkMuted)
                .accessibilityLabel(!item.key ? L("Example") : failed ? L("Not as expected") : L("As expected"))
            Text(verbatim: item.label).textFont(12).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(verbatim: decided).textFont(12).foregroundStyle(failed ? Color.danger : Color.inkMuted)
        }
    }
}

/// A number that counts as it is typed, so that Save never takes an older one.
private struct ThresholdField: View {
    @Binding var value: Double
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        TextField(L("Allow at or above"), text: $text)
            .textFieldStyle(.roundedBorder).frame(width: 70).labelsHidden()
            .focused($typing)
            .onSubmit { commit() }
            .onChange(of: text) { if typing { value = AutoApprovalDraft.threshold(typed: text) } }
            .onChange(of: typing) { if !typing { commit() } }
            // Discarded, or changed elsewhere: also while the field has the keyboard.
            .onChange(of: value) { if AutoApprovalDraft.threshold(typed: text) != value { show() } }
            .onAppear { show() }
            .onDisappear { commit() }
    }

    private func show() { text = value.formatted(.number) }

    private func commit() {
        let typed = AutoApprovalDraft.threshold(typed: text)
        if typed != value { value = typed }
        show()
    }
}

/// The kinds of request, in words.
enum AgentKindName {
    static func of(_ kind: String) -> String {
        switch kind {
        case "edit": L("Edits")
        case "command": L("Commands")
        case "web": L("Web")
        case "outside": L("Outside access")
        case "secrets": L("Secrets")
        case "agents": L("Agents (coordination)")
        case "tools": L("Tools")
        case "loop": L("Repeated actions")
        default: kind
        }
    }
}
