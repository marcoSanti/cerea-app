import CereaCore
import SwiftUI

/// Everything that waits for the user, in all chats and agent sessions, answered from one list.
struct WaitingSheet: View {
    @Bindable var store: MacStore
    @State private var model: WaitingListModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Needs You")).textFont(14, .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            content
            if let problem = model?.problem {
                Text(LiveMapping.words(problem)).textFont(12).foregroundStyle(Color.danger).padding(12)
            }
        }
        .frame(minWidth: 520, idealWidth: 640, minHeight: 360, idealHeight: 580)
        .task {
            guard store.sampleWaiting == nil, let context = store.pages else { return }
            let computers = store.agents.computers.filter { $0.status == .online }.map { (id: $0.id, name: $0.name) }
            let made = WaitingListModel(context, computers: computers)
            model = made
            while !Task.isCancelled {
                await made.load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let items = store.sampleWaiting {
            list(items, incomplete: false)
        } else if let model, model.phase == .loaded {
            list(model.items, incomplete: model.incomplete)
        } else if let model, case .failed = model.phase {
            PlaceholderView(symbol: "exclamationmark.triangle", title: L("What is waiting could not be loaded."),
                            button: L("Try Again")) { Task { await model.load() } }
        } else if store.pages == nil {
            PlaceholderView(symbol: "checkmark.circle", title: L("Nothing is waiting for you"))
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func list(_ items: [WaitingItem], incomplete: Bool) -> some View {
        if items.isEmpty && !incomplete {
            PlaceholderView(symbol: "checkmark.circle", title: L("Nothing is waiting for you"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if incomplete {
                        Text(L("Some agent sessions could not be asked, so this list may be short."))
                            .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(items) { item in row(item) }
                }
                .padding(14)
            }
        }
    }

    private func row(_ item: WaitingItem) -> some View {
        let session: Bool
        if case .session = item.place { session = true } else { session = false }
        let name = item.title.isEmpty ? session ? L("Agent session") : L("Chat") : item.title
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: session ? "terminal" : "bubble.left").foregroundStyle(Color.inkFaint)
                    .accessibilityHidden(true)
                Text(verbatim: PlainText.visible(item.computer.map { "\(name) · \($0)" } ?? name))
                    .textFont(12, .semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Button(session ? L("Open Session") : L("Open Chat")) { open(item.place) }
                    .buttonStyle(.link).textFont(12)
                    .accessibilityLabel(L("Open \(name)"))
            }
            card(item)
        }
    }

    private func block(_ ask: LiveAsk) -> BlockState {
        var mapping = LiveMapping()
        return mapping.card(ask)
    }

    @ViewBuilder private func card(_ item: WaitingItem) -> some View {
        switch block(item.card) {
        case .approval(let approval): ApprovalCard(approval: approval, actions: answering)
        case .question(let question):
            QuestionCard(question: question, actions: answering,
                         draft: Binding(get: { store.answers[question.id] ?? AnswerDraft() },
                                        set: { store.answers[question.id] = $0 }))
        default: EmptyView()
        }
    }

    private var answering: MacActions {
        var actions = store.actions
        actions.answer = { id, action, values in
            Task { @MainActor in
                if let url = await model?.answer(id, action: action, values: values) { store.actions.openLink(url) }
            }
        }
        return actions
    }

    private func open(_ place: WaitingItem.Place) {
        dismiss()
        switch place {
        case .chat(let id): store.select(id)
        case .session(let ref): store.openSession(ref)
        }
    }
}

/// How many chats and sessions wait, above the account row; nothing when none does.
struct WaitingRow: View {
    @Bindable var store: MacStore

    private var count: Int {
        // The engine counts the chats that aren't listed here too.
        (store.sidebar.waiting ?? store.sidebar.chats.filter { $0.mark == .waiting }.count)
            + store.knownSessions.filter { $0.mark == .needsYou }.count
    }

    var body: some View {
        if count > 0 {
            Divider()
            Button { store.waitingShown = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").textFont(12).foregroundStyle(Color.warn)
                        .accessibilityHidden(true)
                    Text(count == 1 ? L("1 needs you") : L("\(String(count)) need you")).textFont(12, .semibold)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").textFont(10).foregroundStyle(Color.inkFaint)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Answer everything that is waiting"))
        }
    }
}
