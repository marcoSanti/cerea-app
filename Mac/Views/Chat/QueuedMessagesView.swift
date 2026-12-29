import CereaCore
import SwiftUI

/// Messages sent while the reply runs, above the box, oldest first. One is in the thread only once
/// it has been sent.
struct QueuedMessagesView: View {
    let items: [LiveWaiting]
    let edit: (String) -> Void
    let cancel: (String) -> Void

    /// Beyond this many the list scrolls.
    private static let shownRows = 5

    private var lines: some View {
        VStack(spacing: 6) {
            ForEach(items) { item in line(item) }
        }
    }

    var body: some View {
        Group {
            if items.count > Self.shownRows {
                ScrollView { lines }.frame(height: 200)
            } else {
                lines
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Messages waiting to be sent"))
    }

    private func line(_ item: LiveWaiting) -> some View {
        let count = item.files
        let shown = item.text.isEmpty && count > 0 ? L("Attached files: \(count)") : item.text
        let status = item.unconfirmed ? L("Not sent yet. It is tried again.")
            : item.paused ? L("Sent once you answer and the reply ends")
            : L("Read at the next step or after the reply")
        return HStack(spacing: 8) {
            Image(systemName: item.unconfirmed ? "exclamationmark.circle" : "clock").textFont(12)
                .accessibilityHidden(true)
            Text(verbatim: shown).textFont(13).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(shown)
            Text(status).textFont(11).foregroundStyle(item.unconfirmed ? Color.warn : Color.inkFaint)
                .lineLimit(2).multilineTextAlignment(.trailing)
            IconButton(symbol: "pencil", label: L("Edit this message"), size: 12) { edit(item.id) }
                .accessibilityValue(Text(verbatim: shown))
                .disabled(item.busy)
            IconButton(symbol: "xmark", label: L("Cancel this message"), size: 12) { cancel(item.id) }
                .accessibilityValue(Text(verbatim: shown))
                .disabled(item.busy)
        }
        .foregroundStyle(Color.inkMuted)
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(Color.line))
    }
}
