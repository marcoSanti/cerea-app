import CereaCore
import SwiftUI

/// The fields of a project that are saved together: for a new one and in its settings.
struct ProjectFields: View {
    @Binding var draft: ProjectDraft
    let knowledge: Bool
    let webSearch: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageSection(title: L("Name")) {
                TextField(L("Grant application"), text: $draft.name).textFieldStyle(.roundedBorder).textFont(13)
                    .accessibilityLabel(L("Name"))
            }
            PageSection(title: L("Description"), note: L("Optional.")) {
                TextField(L("Description"), text: $draft.description, axis: .vertical).lineLimit(1...4)
                    .textFieldStyle(.roundedBorder).textFont(13)
            }
            PageSection(title: L("Instructions"), note: L("Sent with every message. These add to the cost of every reply.")) {
                TextEditor(text: $draft.instructions).textFont(13).scrollContentBackground(.hidden)
                    .frame(minHeight: 110, maxHeight: 220).padding(6)
                    .card(radius: Radius.md)
                    .accessibilityLabel(L("Instructions"))
            }
            if let limit = draft.tooLong {
                Label(L("At most \(String(limit)) characters."), systemImage: "exclamationmark.triangle")
                    .textFont(12).foregroundStyle(Color.danger)
            }
            if webSearch {
                Toggle(L("Web search on by default"), isOn: $draft.webSearch).textFont(13)
            }
            if knowledge {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Search this project's past chats"), isOn: $draft.indexPastChats).textFont(13)
                    Text(L("The assistant can search earlier chats of this project when you refer to them. Chats are copied into the project's search index, from every member in a shared project. Members never see each other's chats."))
                        .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                PageSection(title: L("Passages per reply"), note: L("Shared by files and knowledge bases.")) {
                    Stepper(value: $draft.retrievalLimit, in: ProjectDraft.limits) {
                        Text(verbatim: String(draft.retrievalLimit)).textFont(13).monospacedDigit()
                    }
                    .fixedSize()
                    .accessibilityLabel(L("Passages per reply"))
                    .accessibilityValue(String(draft.retrievalLimit))
                }
            }
        }
    }
}
