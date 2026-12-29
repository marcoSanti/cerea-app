import CereaCore
import SwiftUI

/// The project's own files: searched by its chats, or pinned to be read in full.
struct ProjectFilesSection: View {
    let model: ProjectFilesModel
    /// The server takes files from this user.
    let canAdd: Bool
    let openChat: (String) -> Void
    @State private var removing: ProjectFile? = nil

    var body: some View {
        PageSection(title: L("Project files (\(String(model.items.count)))"), note: note) {
            ProblemLine(problem: model.problem)
            switch model.phase {
            case .loading: ProgressView().controlSize(.small)
            case .failed(let problem):
                HStack(spacing: 8) {
                    ProblemLine(problem: problem)
                    Button(L("Try Again")) { Task { await model.load() } }.buttonStyle(.link).textFont(12)
                }
            case .loaded:
                usage
                if canAdd {
                    AddFiles(adder: model.adder, add: { model.add($0) }) { list }
                } else {
                    list
                }
            }
        }
        .task { await model.load() }
        .task(id: model.preparing) { await model.follow() }
        .confirmationDialog(L("Remove this file from the project?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { file in
            Button(L("Remove"), role: .destructive) { Task { await model.remove(file) } }
        } message: { file in
            Text(L("“\(file.name)” stops being searched, and the chats here stop reading it if it is pinned."))
        }
    }

    @ViewBuilder private var list: some View {
        if model.items.isEmpty && model.adder.items.isEmpty {
            Text(canAdd ? L("No files yet. Drop files here or add them. Chats in this project search them.")
                     : L("No files yet."))
                .textFont(12).foregroundStyle(Color.inkFaint)
                .frame(maxWidth: .infinity).padding(.vertical, 18)
                .card(radius: Radius.md)
        }
        ForEach(model.items) { row($0) }
    }

    private var note: String {
        let start = L("Members can search these files. Pin one to send it in full instead.")
        guard let count = model.maxFiles, let bytes = model.maxFileBytes else { return start }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return start + " " + L("Up to \(String(count)) files, \(size) each.")
    }

    @ViewBuilder private var usage: some View {
        if let most = model.maxPinnedChars, most > 0, model.usedChars > 0 {
            // The web warns from two thirds of the limit.
            let much = model.usedChars * 3 > most * 2
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(min(model.usedChars, most)), total: Double(most))
                    .tint(much ? Color.warn : Color.brandSolid).frame(maxWidth: 320)
                    .accessibilityLabel(L("How much of the limit this project's pinned files use"))
                Text(L("Pinned: \(model.usedChars.formatted()) of \(most.formatted()) characters"))
                    .textFont(11).foregroundStyle(Color.inkMuted)
                if much {
                    Text(L("That is a lot to read each time. Replies in this project will be slower and cost more."))
                        .textFont(11).foregroundStyle(Color.warn)
                }
            }
        }
    }

    private func row(_ file: ProjectFile) -> some View {
        let status = file.status.known
        return HStack(spacing: 8) {
            Image(systemName: status == .failed ? "exclamationmark.triangle" : file.pinned == true ? "pin.fill" : "doc.text")
                .textFont(13).foregroundStyle(status == .failed ? Color.danger : .inkMuted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name).textFont(13).lineLimit(1).truncationMode(.middle).help(file.name)
                Text(verbatim: facts(file)).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                if status == .failed {
                    Text(verbatim: (file.error ?? L("could not be read")) + " " + L("The chats here cannot search it."))
                        .textFont(11).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if status == .pending || model.working.contains(file.id) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(status == .pending ? L("Preparing") : L("Working"))
            }
            if let chat = file.conversationId, file.mine == true {
                Button(L("Open Chat")) { openChat(chat) }.buttonStyle(.link).textFont(12)
            }
            if file.canManage == true {
                if status == .failed {
                    Button(L("Retry")) { Task { await model.retry(file) } }.buttonStyle(.link).textFont(12)
                        .accessibilityLabel(L("Retry \(file.name)"))
                }
                if file.pinned == true || file.hasText == true {
                    Button(file.pinned == true ? L("Unpin") : L("Pin")) {
                        Task { await model.pin(file, file.pinned != true) }
                    }
                    .buttonStyle(.link).textFont(12).disabled(model.working.contains(file.id))
                    .accessibilityLabel(file.pinned == true ? L("Unpin \(file.name)") : L("Pin \(file.name)"))
                }
                IconButton(symbol: "trash", label: L("Remove \(file.name)"), size: 12) { removing = file }
                    .disabled(model.working.contains(file.id))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .card(radius: Radius.md)
    }

    private func facts(_ file: ProjectFile) -> String {
        var out: [String] = []
        if file.status.known == .pending { out.append(L("Preparing")) }
        if let size = file.size { out.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let chars = file.chars, chars > 0 { out.append(L("\(chars.formatted()) characters")) }
        if let who = file.mine == true ? L("you") : file.addedBy {
            out.append(file.origin == "assistant" ? L("added by the assistant in \(who)'s chat") : L("added by \(who)"))
        }
        return out.joined(separator: " · ")
    }
}
