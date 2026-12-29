import CereaCore
import SwiftUI

/// The names and pictures of the kinds of artifact, as the panel and the cards show them.
extension ArtifactKind {
    var symbol: String {
        switch self {
        case .html: "macwindow"
        case .svg: "scribble.variable"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .markdown: "doc.text"
        case .react: "atom"
        case .mermaid: "point.3.connected.trianglepath.dotted"
        case .table: "tablecells"
        case .slides: "rectangle.on.rectangle"
        }
    }

    var label: String {
        switch self {
        case .html: L("Web page")
        case .svg: L("Drawing")
        case .code: L("Code")
        case .markdown: L("Document")
        case .react: L("Interactive page")
        case .mermaid: L("Diagram")
        case .table: L("Table")
        case .slides: L("Slides")
        }
    }
}

/// Something the assistant made. It opens in the panel beside the chat.
struct ArtifactCard: View {
    let artifact: ArtifactState
    let store: MacStore
    let open: () -> Void

    private var kind: ArtifactKind { ArtifactKind.normalize(artifact.kind) }
    // One still being written has no number yet; earlier messages may hold what a change is of.
    private var linked: Bool {
        artifact.version != -1 || !artifact.complete || store.transcript.items.awaitsHistory(artifact.version)
    }

    /// The version this card is of, when it is one of the open chat's.
    private var version: ArtifactVersion? {
        guard !artifact.identifier.isEmpty,
              let version = store.transcript.items.artifact(artifact.identifier)?.version(artifact.version),
              version.content == artifact.content else { return nil }
        return version
    }

    private var marked: Bool {
        if case .artifact(let identifier, _) = store.panel { return identifier == artifact.identifier && version != nil }
        return false
    }

    private var detail: String {
        if !linked { return L("This change could not be linked to an artifact.") }
        var parts = [kind == .code ? artifact.language ?? kind.label : kind.label]
        if let version {
            if version.deleted { parts.append(L("Deleted")) }
            let count = store.transcript.items.artifact(artifact.identifier)?.versions.count ?? 1
            if count > 1 { parts.append(L("Version \(version.number)")) }
            if version.failedPairs > 0 { parts.append(L("\(version.failedPairs) changes did not match")) }
            if version.interrupted { parts.append(L("Not finished")) }
            if version.number < count { parts.append(L("A newer version exists")) }
        }
        if !artifact.complete && version?.interrupted != true { parts.append(L("Writing…")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: kind.symbol).textFont(15).foregroundStyle(Color.inkMuted).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: artifact.title).textFont(13, .medium).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if linked { Image(systemName: "sidebar.right").textFont(12).foregroundStyle(Color.inkFaint) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!linked)
        .card(radius: Radius.md, stroke: marked ? .brand : .line)
        .help(artifact.title)
        .accessibilityLabel(L("Open \(artifact.title)"))
        .accessibilityValue(detail)
        .accessibilityAddTraits(marked ? .isSelected : [])
    }
}

/// The user edited an artifact here.
struct EditedCard: View {
    let artifact: ArtifactState
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label(L("You edited “\(artifact.title)”"), systemImage: "pencil")
                .textFont(12).foregroundStyle(Color.inkMuted).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: Radius.md)
    }
}
