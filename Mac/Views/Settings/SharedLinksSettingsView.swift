import CereaCore
import SwiftUI

/// Settings, Shared Links: the public links to the user's artifacts, and ending them.
struct SharedLinksSettingsView: View {
    let store: MacStore
    let context: PageContext
    @State private var revoking: SharedLink?

    private var page: SharedLinksPageModel {
        store.resourceView.model(context, "links") { SharedLinksPageModel($0) }
    }

    var body: some View {
        let page = page
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Links you made to artifacts. Revoking one stops its address from working."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !page.enabled {
                Text(L("Sharing is switched off: no link opens until it is switched on again."))
                    .font(.footnote).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            }
            ResourceProblemLine(problem: page.problem, what: L("Not revoked."))
            ListStates(phase: page.phase, empty: page.links.isEmpty, nothing: L("No shared links yet."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(page.links) { row(page, $0) }
                    }
                }
            }
        }
        .padding(16)
        .frame(height: 560)
        .task(id: ObjectIdentifier(page)) { await page.load() }
        .confirmationDialog(L("Revoke the link to “\(revoking?.title ?? "")”?"), isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { link in
            Button(L("Revoke"), role: .destructive) { Task { await page.revoke(link.id) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("The address stops working and can't be brought back."))
        }
    }

    private func row(_ page: SharedLinksPageModel, _ link: SharedLink) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: link.title).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail(link)).textFont(11).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if link.status == "active" {
                Button(L("Revoke…")) { revoking = link }
                    .controlSize(.small).disabled(page.revoking.contains(link.id))
                    .accessibilityLabel(L("Revoke the link to \(link.title)"))
            } else {
                ResourceTag(text: link.status == "revoked" ? L("Revoked") : L("Expired"))
            }
        }
        .padding(10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    private func detail(_ link: SharedLink) -> String {
        var parts = [link.audience == "anyone" ? L("Anyone") : L("Signed-in users")]
        if link.source == "agent" { parts.append(L("Agent on \(link.conversationTitle ?? "")")) }
        else if let title = link.conversationTitle, !title.isEmpty { parts.append(title) }
        if let made = day(link.createdAt) { parts.append(L("Created \(made)")) }
        if let ends = day(link.expiresAt) { parts.append(L("Expires \(ends)")) }
        else { parts.append(L("Never expires")) }
        parts.append(link.views == 1 ? L("1 view") : L("\(link.views ?? 0) views"))
        return parts.joined(separator: " · ")
    }

    private func day(_ text: String?) -> String? {
        guard let text else { return nil }
        let form = ISO8601DateFormatter()
        form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = form.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        return date?.formatted(date: .abbreviated, time: .omitted)
    }
}
