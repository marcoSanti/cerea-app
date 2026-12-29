import CereaCore
import SwiftUI

/// Notes every chat of the project reads.
struct ProjectNotesSection: View {
    @Bindable var model: ProjectNotesModel
    /// The server takes notes from this user.
    let canAdd: Bool
    let openChat: (String) -> Void
    @State private var deleting: ProjectNote? = nil

    var body: some View {
        PageSection(title: L("Project notes (\(String(model.items.count)))"), note: note) {
            ProblemLine(problem: model.problem)
            switch model.phase {
            case .loading: ProgressView().controlSize(.small)
            case .failed(let problem):
                HStack(spacing: 8) {
                    ProblemLine(problem: problem)
                    Button(L("Try Again")) { Task { await model.load() } }.buttonStyle(.link).textFont(12)
                }
            case .loaded:
                if model.items.isEmpty {
                    Text(canAdd ? L("No project notes yet. Add one, or ask the assistant to remember something.")
                             : L("No project notes yet."))
                        .textFont(12).foregroundStyle(Color.inkFaint)
                }
                if !model.omitted.isEmpty {
                    Text(L("The oldest notes no longer fit, so the assistant does not see them."))
                        .textFont(12).foregroundStyle(Color.warn)
                }
                ForEach(model.items) { row($0) }
                if canAdd && !model.full { adding }
            }
        }
        .task { await model.load() }
        .confirmationDialog(L("Delete this note?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { note in
            Button(L("Delete"), role: .destructive) { Task { await model.delete(note) } }
        }
    }

    private var note: String {
        var text = L("Every chat reads these notes, so keep passwords out.")
        if let most = model.maxNotes { text += " " + L("Up to \(String(most)); when they do not fit, the oldest are left out.") }
        return text
    }

    private var adding: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TextField(L("Deploys go through the release branch; staging is reset every Monday"), text: $model.draft, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder).textFont(13).accessibilityLabel(L("New note"))
            Button(L("Add Note")) {
                let text = model.draft
                Task { if await model.add(text), model.draft == text { model.draft = "" } }
            }
            .buttonStyle(AppButtonStyle()).disabled(model.busy || !model.fits(model.draft))
        }
    }

    @ViewBuilder private func row(_ note: ProjectNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.editing == note.id {
                TextField(L("Edit note"), text: $model.edited, axis: .vertical).lineLimit(1...10)
                    .textFieldStyle(.roundedBorder).textFont(13)
                HStack(spacing: 8) {
                    Button(L("Save")) {
                        let text = model.edited
                        Task { if await model.change(note, text) { model.editing = nil } }
                    }
                    .buttonStyle(AppButtonStyle(kind: .primary)).disabled(model.busy || !model.fits(model.edited))
                    Button(L("Cancel")) { model.editing = nil }.buttonStyle(AppButtonStyle())
                }
            } else {
                Text(verbatim: note.text).textFont(13).textSelection(.enabled)
                    .foregroundStyle(model.omitted.contains(note.id) ? Color.inkFaint : .ink)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text(verbatim: facts(note)).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                    Spacer(minLength: 4)
                    if let chat = note.conversationId, note.mine == true {
                        Button(L("Open Chat")) { openChat(chat) }.buttonStyle(.link).textFont(12)
                    }
                    if note.canManage == true {
                        Button(L("Edit")) { model.edited = note.text; model.editing = note.id }.buttonStyle(.link).textFont(12)
                        Button(L("Delete")) { deleting = note }.buttonStyle(.link).textFont(12).disabled(model.busy)
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: Radius.md)
    }

    private func facts(_ note: ProjectNote) -> String {
        var out: [String] = []
        if let who = note.mine == true ? L("you") : note.author {
            out.append(note.source == "model" ? L("Remembered in a chat of \(who)") : L("Added by \(who)"))
        }
        if let text = note.createdAt, let date = parseDate(text) {
            out.append(date.formatted(.dateTime.day().month(.abbreviated).year()))
        }
        if model.omitted.contains(note.id) { out.append(L("Not used any more")) }
        return out.joined(separator: " · ")
    }
}
