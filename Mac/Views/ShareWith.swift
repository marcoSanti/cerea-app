import CereaCore
import SwiftUI

/// Who something is shared with, and adding a user by address or a group by name.
struct ShareWith: View {
    let members: [ProjectDetail.Member]
    /// The groups offered; any other can be typed. A share names a group by its `id`.
    let groups: [BillingAccount]
    let busy: Bool
    /// True when added: the field is emptied.
    let add: (_ kind: String, _ principal: String) async -> Bool
    let remove: (ProjectDetail.Member) -> Void
    @State private var kind = "user"
    @State private var principal = ""
    @State private var added = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker(L("With"), selection: $kind) {
                    Text(L("A user")).tag("user")
                    Text(L("A group")).tag("group")
                }
                .labelsHidden().fixedSize()
                TextField(kind == "user" ? L("Their email address") : L("Group name"), text: $principal)
                    .textFieldStyle(.roundedBorder).textFont(13).frame(maxWidth: 280)
                    .onSubmit(share)
                if kind == "group" && !groups.isEmpty {
                    Menu(L("Choose")) {
                        ForEach(groups) { group in Button(group.name) { principal = group.id } }
                    }
                    .fixedSize()
                }
                Button(L("Share"), action: share).buttonStyle(AppButtonStyle()).disabled(busy || !ready)
            }
            if added {
                Text(L("Added. They will see it next time they open Projects.")).textFont(12).foregroundStyle(Color.ok)
            }
            ForEach(members, id: \.self) { member in
                HStack(spacing: 8) {
                    Image(systemName: member.kind == "group" ? "person.3" : "person").textFont(12)
                        .foregroundStyle(Color.inkMuted).accessibilityHidden(true)
                    Text(verbatim: member.principal).textFont(13).lineLimit(1).truncationMode(.middle)
                    Text(member.kind == "group" ? L("Group") : L("User")).textFont(11).foregroundStyle(Color.inkFaint)
                    Spacer(minLength: 4)
                    Button(L("Remove")) { added = false; remove(member) }.buttonStyle(.link).textFont(12).disabled(busy)
                        .accessibilityLabel(L("Remove \(member.principal)"))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .card(radius: Radius.md)
            }
        }
        .onChange(of: principal) { _, text in if !text.isEmpty { added = false } }
    }

    private var ready: Bool {
        let text = principal.trimmingCharacters(in: .whitespacesAndNewlines)
        // The server takes addresses for users.
        return kind == "user" ? text.contains("@") : !text.isEmpty
    }

    private func share() {
        guard ready, !busy else { return }
        let (kind, text) = (kind, principal)
        Task {
            if await add(kind, text) {
                principal = ""
                added = true
            }
        }
    }
}
