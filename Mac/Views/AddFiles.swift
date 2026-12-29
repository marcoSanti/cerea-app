import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// Adding files to a list of the server: a button, dropping onto what it wraps, and each file's
/// progress or refusal.
struct AddFiles<Content: View>: View {
    let adder: FileAdder
    var title = L("Add Files…")
    let add: ([URL]) -> Void
    @ViewBuilder var content: () -> Content
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(title, action: choose).buttonStyle(AppButtonStyle())
                if adder.working {
                    ProgressView().controlSize(.small)
                    Button(L("Stop")) { adder.cancel() }.buttonStyle(.link).textFont(12)
                }
            }
            ForEach(adder.items) { AddedFileRow(item: $0) { adder.dismiss($0) } }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(Color.brandSolid, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            add(files)
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.begin { answer in
            guard answer == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in add(urls) }
        }
    }
}

private struct AddedFileRow: View {
    let item: FileAdder.Item
    let dismiss: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.failure == nil ? "arrow.up.doc" : "exclamationmark.triangle")
                .textFont(13).foregroundStyle(item.failure == nil ? Color.inkMuted : .danger)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).textFont(13).lineLimit(1).truncationMode(.middle)
                if let failure = item.failure {
                    Text(verbatim: words(failure)).textFont(11).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView(value: Double(item.sent), total: Double(max(item.size, 1)))
                        .progressViewStyle(.linear).frame(maxWidth: 220)
                        .accessibilityLabel(L("Adding \(item.name)"))
                }
            }
            Spacer(minLength: 4)
            if item.failure != nil {
                IconButton(symbol: "xmark", label: L("Dismiss"), size: 10) { dismiss(item.id) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .card(radius: Radius.md)
    }

    private func words(_ failure: FileAdder.Failure) -> String {
        switch failure {
        case .folder: L("Folders can't be added. Add the files you want one by one.")
        case .tooLarge(let bytes): L("Larger than \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)).")
        case .unreadable: L("The file couldn't be read.")
        case .tooMany: L("There is no room for more files.")
        case .server(let problem): LiveMapping.words(problem)
        }
    }
}
