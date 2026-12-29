import AppKit
import CereaCore
import SwiftUI

/// A link to be made or managed, with what its dialog says about the content.
struct ShareRequest: Identifiable {
    let model: ShareLinkModel
    /// What it is, as "Document, version 2".
    let subtitle: String
    /// The start of a text.
    var excerpt = ""
    var id: ObjectIdentifier { ObjectIdentifier(model) }
}

extension MacStore {
    /// The server makes public links, and there is an account to make them in.
    @MainActor var canShareLinks: Bool { offers("artifactSharing") }

    @MainActor func shareLink(_ target: ShareTarget, subtitle: String, excerpt: String = "") {
        guard let context = pages else { return }
        sharing = ShareRequest(model: ShareLinkModel(context, target: target), subtitle: subtitle,
                               excerpt: String(excerpt.prefix(280)))
    }
}

/// "Share Link": make, change and revoke the public link to one artifact, with plain words on who
/// sees what. The address is shown once, when the link is made or given a new one.
struct ShareLinkSheet: View {
    let request: ShareRequest
    let close: () -> Void
    @State private var revoking = false
    @State private var copied = false

    private var model: ShareLinkModel { request.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Share Link")).textFont(15, .semibold).accessibilityAddTraits(.isHeader)
            preview
            switch model.phase {
            case .loading:
                ProgressView(L("Loading…")).controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
            case .failed(let problem):
                ResourceProblemLine(problem: problem)
                Button(L("Try Again")) { Task { await model.load() } }
            case .loaded:
                if model.enabled {
                    choices
                    notice
                    link
                } else {
                    Text(L("Sharing is switched off: no link opens until it is switched on again."))
                        .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
                }
                ResourceProblemLine(problem: model.problem)
                if let note = model.note {
                    Text(words(note)).textFont(12).foregroundStyle(Color.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .task { await model.load() }
        .onChange(of: model.address) { _, _ in copied = false }
        .confirmationDialog(L("Revoke this link?"), isPresented: $revoking) {
            Button(L("Revoke"), role: .destructive) { Task { await model.revoke() } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("The address stops working and can't be brought back."))
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: model.target.title).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
            Text(verbatim: request.subtitle).textFont(11).foregroundStyle(Color.inkFaint)
            if let other = model.otherVersion {
                Text(L("This link shows version \(other)")).textFont(11, .semibold).foregroundStyle(Color.inkMuted)
            } else if !request.excerpt.isEmpty {
                Text(verbatim: request.excerpt).textFont(11).foregroundStyle(Color.inkMuted).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Preview"))
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Who can open it"), selection: Binding(
                get: { model.shownAudience }, set: { value in Task { await model.setAudience(value) } })) {
                Text(L("Signed-in users of this site")).tag("signed_in")
                Text(L("Anyone with the link")).tag("anyone")
            }
            .pickerStyle(.radioGroup)
            Picker(L("Expires"), selection: Binding(
                get: { model.shownExpiry() ?? 0 }, set: { value in Task { await model.setExpiry(value == 0 ? nil : value) } })) {
                Text(L("After 7 days")).tag(7)
                Text(L("After 30 days")).tag(30)
                Text(L("After 90 days")).tag(90)
                Text(L("Never")).tag(0)
            }
            .fixedSize()
            if let ends = model.existing?.expiresAt.flatMap(parseDate) {
                Text(L("Expires on \(ends.formatted(date: .abbreviated, time: .omitted))"))
                    .textFont(11).foregroundStyle(Color.inkFaint)
            }
        }
        .disabled(model.busy)
    }

    private var notice: some View {
        let who = model.shownAudience == "anyone" ? L("Anyone with the link sees exactly this content.")
            : L("Any signed-in user with the link sees exactly this content.")
        let frozen: String = if case .agent = model.target.source {
            L("It is a copy of this version, kept on the server: later changes to the file on the computer do not appear unless you update the link. If you delete this copy or its session, the link stops working.")
        } else {
            L("It is a copy of this version: later changes in the chat do not appear unless you update the link.")
        }
        let name = L("They also see your name.")
        return Text(verbatim: who + " " + frozen + " " + name)
            .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.warnSubtle, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    @ViewBuilder private var link: some View {
        if let address = model.address {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: address.absoluteString).textFont(11).monospaced().textSelection(.enabled)
                    .lineLimit(3).truncationMode(.middle).padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityLabel(L("Link"))
                HStack(spacing: 8) {
                    Button(copied ? L("Copied") : L("Copy Link")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address.absoluteString, forType: .string)
                        copied = true
                    }
                    ShareButton { address }.frame(width: 26, height: 24)
                }
                Text(L("Copy it now: this link is not shown again. You can replace it with a new one at any time."))
                    .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
            }
        } else if let existing = model.existing {
            let made = existing.createdAt.flatMap(parseDate)?.formatted(date: .abbreviated, time: .omitted) ?? "–"
            Text(L("This link was made on \(made). Views: \(String(existing.views ?? 0)). Its address is not stored; replace it to get a new one."))
                .textFont(11).foregroundStyle(Color.inkFaint).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Button(L("Done"), action: close).keyboardShortcut(.cancelAction)
        }
        .overlay(alignment: .leading) {
            if model.phase == .loaded && model.enabled {
                HStack(spacing: 8) {
                    if model.existing == nil {
                        Button(L("Create Link")) { Task { await model.create() } }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    } else {
                        Button(L("Revoke…")) { revoking = true }
                        Button(L("Replace Link")) { Task { await model.replace() } }
                        Button(L("Update to Latest")) { Task { await model.updateToLatest() } }.disabled(!model.behind)
                    }
                }
                .disabled(model.busy)
            }
        }
    }

    private func words(_ note: ShareLinkModel.Note) -> String {
        switch note {
        case .revoked: L("The link no longer works.")
        case .replaced: L("The old link no longer works. Copy the new one.")
        case .updated: L("The link now shows the latest version.")
        case .exists: L("There is already a link to this.")
        }
    }
}
