import AppKit
import CereaCore
import SwiftUI

/// Where files are added: dropped on it, or picked.
struct ResourceUploadZone: View {
    let title: String
    var hint: String = ""
    let add: ([URL]) -> Void
    @State private var over = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.and.arrow.down").font(.system(size: 18)).foregroundStyle(Color.inkFaint)
                .accessibilityHidden(true)
            Text(verbatim: title).textFont(13).foregroundStyle(Color.inkMuted)
            Button(L("Choose Files…")) { choose() }
            if !hint.isEmpty {
                Text(verbatim: hint).textFont(11).foregroundStyle(Color.inkFaint).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(over ? Color.sunken : Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            .strokeBorder(over ? Color.brand : Color.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
            if !files.isEmpty { add(files) }
            return !files.isEmpty
        } isTargeted: { over = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { add(panel.urls) }
    }
}

/// The files on their way, with how far each is and why one did not arrive.
struct ResourceUploadList: View {
    let queue: ResourceUploadQueue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(queue.items) { row($0) }
        }
    }

    private func row(_ item: ResourceUploadQueue.Item) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).textFont(12).lineLimit(1).truncationMode(.middle)
                Text(verbatim: words(item)).textFont(11).foregroundStyle(item.failed ? Color.danger : Color.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.state == .uploading {
                ProgressView(value: item.fraction).frame(width: 120)
                    .accessibilityLabel(L("Uploading \(item.name)"))
            } else if item.state == .adding {
                ProgressView().controlSize(.small)
            }
            if case .failed = item.state {
                Button(L("Try Again")) { queue.retry(item.id) }.controlSize(.small)
            }
            Button { queue.remove(item.id) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.plain).foregroundStyle(Color.inkMuted)
                .help(L("Remove from the list"))
                .accessibilityLabel(L("Remove \(item.name) from the list"))
        }
    }

    private func words(_ item: ResourceUploadQueue.Item) -> String {
        switch item.state {
        case .waiting: L("Waiting")
        case .uploading: L("Uploading")
        case .adding: L("Adding")
        case .failed(let problem): LiveMapping.words(problem)
        case .tooLarge: L("The file is too large.")
        case .unreadable: L("The file could not be read.")
        }
    }
}
