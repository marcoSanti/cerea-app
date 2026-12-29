import CereaCore
import SwiftUI

/// Settings, "Chats": how the user writes and what the assistant does, as in the web's application
/// settings.
struct ChatSettingsView: View {
    @Bindable var store: MacStore
    @AppStorage(LongPaste.directKey, store: AppDefaults.current) private var directPaste = false
    @AppStorage(SmoothMarkdown.asTheyComeKey, store: AppDefaults.current) private var asTheyCome = false
    @State private var confirmingDelete = false
    @State private var deleteProblem: LiveProblem?
    @State private var deleted = false

    var body: some View {
        Form {
            Section(L("Writing")) {
                Toggle(isOn: $directPaste) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Paste long text into the message"))
                        Text(L("When off, a long paste is attached as a file.")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Picker(L("Replies appear"), selection: $asTheyCome) {
                    Text(L("Smoothly")).tag(false)
                    Text(L("As they come")).tag(true)
                }
            }
            if let context = store.pages {
                account(context.userSettings, context)
            } else {
                Section { Text(L("Not signed in")).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .task(id: store.pages.map(ObjectIdentifier.init)) { await store.pages?.userSettings.load() }
    }

    @ViewBuilder private func account(_ settings: SettingsStore, _ context: PageContext) -> some View {
        AccountSettings(store: settings) { current in
            Section(L("Replies")) {
                if context.has("webSearch") {
                    AccountToggle(store: settings, title: L("Search the web when available"),
                                  help: L("Turn off to stop web search in all your chats."),
                                  isOn: current.webSearchEnabled ?? true, change: SettingsStore.Change.webSearch,
                                  field: "webSearch")
                }
                approvals(settings, current, automatic: context.has("toolApprovalAuto"))
                reader(settings, current)
            }
            LocationSection(store: settings, current: current)
            Section {
                Button(L("Delete All Chats…"), role: .destructive) { confirmingDelete = true }
                    .disabled(settings.deletingChats)
                    .sheet(isPresented: $confirmingDelete) {
                        DeleteSheet(context: context, scope: .all, kind: .all,
                                    title: L("Delete all your chats, including those in projects?"),
                                    confirm: L("Delete All")) {
                            Text(L("This can't be undone.")).textFont(13)
                        } delete: { delete(settings, $0) }
                    }
                if settings.deletingChats { ProgressView().controlSize(.small) }
                if let deleteProblem {
                    Label(LiveMapping.words(deleteProblem), systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color.danger)
                }
                if deleted { Label(L("Your chats were deleted."), systemImage: "checkmark.circle") }
            }
        }
    }

    private func delete(_ settings: SettingsStore, _ sessions: SessionsDecision) {
        deleteProblem = nil
        deleted = false
        Task {
            switch await settings.deleteAllChats(sessions: sessions) {
            case .done:
                deleted = true
                store.drafts = Drafts()
                store.newChat()
            case .failed(let problem): deleteProblem = problem
            case .cancelled: break
            }
        }
    }

    private func approvals(_ settings: SettingsStore, _ current: CereaCore.Settings, automatic: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(selection: Binding(
                get: { current.toolApprovalPolicy?.known == .alwaysAllow },
                set: { settings.change(.toolApproval($0 ? .alwaysAllow : .manual)) })) {
                Text(L("Ask each time")).tag(false)
                Text(automatic ? L("A reviewer asks only when unsure") : L("Always allow")).tag(true)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Asking before acting"))
                    Text(L("Whether the assistant opens web pages and uses connectors on its own."))
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            SettingFailure(store: settings, field: "toolApproval")
        }
    }

    @ViewBuilder private func reader(_ settings: SettingsStore, _ current: CereaCore.Settings) -> some View {
        if !settings.documentReaders.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Picker(selection: Binding(get: { current.documentReaderId ?? "" },
                                          set: { settings.change(.documentReader($0.isEmpty ? nil : $0)) })) {
                    Text(L("The administrator's choice")).tag("")
                    ForEach(settings.documentReaders) { Text(verbatim: $0.id).tag($0.id) }
                    if let chosen = current.documentReaderId, !settings.documentReaders.contains(where: { $0.id == chosen }) {
                        Text(verbatim: chosen).tag(chosen)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Document reader"))
                        Text(L("Reads the PDF and Office files you attach.")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                SettingFailure(store: settings, field: "documentReader")
            }
        }
    }
}
