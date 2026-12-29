import CereaCore
import SwiftUI

/// A file a coding agent showed, in the session's transcript; opening it puts it beside the session.
struct ShownFileCard: View {
    let file: PresentedFile
    let store: MacStore
    @Environment(\.agentContext) private var agent

    private var session: SessionState? {
        [store.agentSession, store.agentBeside].compactMap { $0 }.first { $0.ref == agent?.ref }
    }

    private var symbol: String {
        switch file.kind {
        case "image": "photo"
        case "pdf": "doc.richtext"
        case "html", "slides", "react": "macwindow"
        case "csv": "tablecells"
        case "code": "chevron.left.forwardslash.chevron.right"
        default: "doc.text"
        }
    }

    var body: some View {
        Button {
            guard let session else { return }
            store.present(.shown(file, session.ref, workspace: session.workspaceID))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).textFont(18).foregroundStyle(Color.inkMuted).frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.name).textFont(13, .medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: detail).textFont(11).foregroundStyle(Color.inkFaint).lineLimit(1)
                        .truncationMode(.middle)
                    if let note = file.note {
                        Text(verbatim: note).textFont(12).foregroundStyle(Color.inkMuted)
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Text(L("Open")).textFont(12).foregroundStyle(Color.inkMuted)
            }
            .padding(12)
            .frame(maxWidth: 420, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session == nil)
        .help(file.path)
    }

    private var detail: String {
        file.path + " · " + ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)
    }
}
