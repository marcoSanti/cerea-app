import AppKit
import CereaCore
import SwiftUI

/// The "+" of the message box: files, recordings, pictures to draw, web search.
struct AddMenu: View {
    let store: MacStore
    @Binding var draft: String

    private var choices: LiveChoices { store.composer.choices }
    /// The computers whose browser is ready; "Open Browser…" is offered only with one.
    @State private var browsers: [BrowserChoice] = []
    @State private var browserSheet = false

    var body: some View {
        Menu {
            Button(L("Attach Files…")) { pickFiles(store) }
            if choices.canAudio {
                Button(L("Add Audio… (transcribed for the chat)")) { pickFiles(store) }
            }
            if choices.canImage {
                Button(L("Create an Image")) {
                    let starter = L("Create an image of ")
                    let written = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft = written.isEmpty ? starter : written + "\n\n" + starter
                }
            }
            if let search = choices.webSearch {
                Divider()
                // The chat's own choice: not before the chosen chat is read.
                Toggle(L("Web Search"), isOn: Binding(get: { search }, set: { store.chatActions.setWebSearch($0) }))
                    .disabled(store.opening)
            }
            if !browsers.isEmpty {
                Divider()
                Button(L("Open Browser…")) { browserSheet = true }
            }
        } label: {
            Image(systemName: "plus").textFont(14).frame(width: 26, height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help(L("Attach files (⌘O)"))
        .accessibilityLabel(L("Add to the message"))
        .task(id: store.selection) { browsers = await store.chatActions.browserComputers() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { browsers = await store.chatActions.browserComputers() }
        }
        .sheet(isPresented: $browserSheet) {
            OpenBrowserSheet(store: store, computers: browsers) { browserSheet = false }
        }
    }
}

/// Whether the assistant asks before it acts, in this chat.
struct ApprovalMenu: View {
    let store: MacStore

    private var choices: LiveChoices { store.composer.choices }
    private var second: String { choices.reviewer ? L("Auto") : L("Allow") }
    private var label: String { choices.asks ? L("Ask") : second }

    var body: some View {
        Menu {
            Picker(L("Permissions"), selection: Binding(get: { choices.asks }, set: { store.chatActions.setAsks($0) })) {
                Text(L("Ask: asks before actions that change something")).tag(true)
                Text(choices.reviewer ? L("Auto: a reviewer checks each action and asks you when unsure")
                                      : L("Allow: goes ahead without asking, in this chat only")).tag(false)
            }
            .pickerStyle(.inline)
            // The account's setting: it also holds for every chat that has no choice of its own.
            Menu(L("Default for All Chats")) {
                Picker(L("For chats without a choice of their own"), selection: Binding(get: { choices.newChatsAsk },
                                                                     set: { store.chatActions.setNewChatsAsk($0) })) {
                    Text(L("Ask")).tag(true)
                    Text(second).tag(false)
                }
                .pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: choices.asks ? "shield" : "checkmark.shield").textFont(13)
                if !choices.asks { Text(second).textFont(12, .medium) }
            }
            .foregroundStyle(choices.asks ? Color.inkMuted : Color.brand)
            .padding(.horizontal, 7).frame(height: 26)
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help(L("Permissions: \(label)"))
        .accessibilityLabel(L("Permissions: \(label)"))
    }
}

/// The knowledge bases this chat reads from.
struct KnowledgeButton: View {
    let store: MacStore
    @State private var shown = false
    @State private var all: [LiveChoices.Base]? = nil
    @State private var failed = false

    private var chosen: [LiveChoices.Base] { store.composer.choices.knowledge }

    var body: some View {
        Button { shown = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "books.vertical").textFont(13)
                if !chosen.isEmpty { Text(verbatim: "\(chosen.count)").textFont(11, .medium).monospacedDigit() }
            }
            .padding(.horizontal, 7).frame(height: 26)
        }
        .buttonStyle(QuietButtonStyle())
        .help(L("Knowledge bases"))
        .accessibilityLabel(L("Knowledge bases, \(chosen.count) on"))
        .popover(isPresented: $shown, arrowEdge: .top) {
            KnowledgeList(all: all, chosen: chosen, failed: failed, canChange: store.composer.choices.knowledgeOffered && !store.opening) {
                store.chatActions.setKnowledge($0)
            }
            .task {
                failed = false
                let found = await store.chatActions.knowledgeChoices()
                if let found { all = found } else { failed = all == nil }
            }
        }
    }
}

struct KnowledgeList: View {
    /// Nil while being read.
    let all: [LiveChoices.Base]?
    let chosen: [LiveChoices.Base]
    var failed = false
    var canChange = true
    let set: ([LiveChoices.Base]) -> Void

    /// The chosen ones also when the list does not have them.
    private var rows: [LiveChoices.Base] {
        let known = all ?? []
        return known + chosen.filter { base in !known.contains { $0.id == base.id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Knowledge bases")).textFont(12, .semibold).accessibilityAddTraits(.isHeader)
            if failed && chosen.isEmpty {
                Text(L("Could not load knowledge bases")).textFont(12).foregroundStyle(Color.warn)
            } else if all == nil && rows.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("Loading knowledge bases…")).textFont(12).foregroundStyle(Color.inkFaint)
                }
            } else if rows.isEmpty {
                Text(L("No knowledge bases yet. Create one from the Knowledge screen."))
                    .textFont(12).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { base in
                            Toggle(isOn: Binding(get: { chosen.contains { $0.id == base.id } }, set: { on in
                                set(on ? chosen + [base] : chosen.filter { $0.id != base.id })
                            })) {
                                Text(verbatim: base.name).textFont(13).lineLimit(1).truncationMode(.tail)
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!canChange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
    }
}
