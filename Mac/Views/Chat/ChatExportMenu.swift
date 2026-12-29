import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// "Save Chat": the chat as a Markdown or JSON file, with or without the tool calls.
struct ChatExportMenu: View {
    let store: MacStore
    @AppStorage("exportWithTools", store: AppDefaults.current) private var withTools = true
    @State private var working = false

    var body: some View {
        Menu {
            Button(L("Save as Markdown…")) { save(.markdown) }
            Button(L("Save as JSON…")) { save(.json) }
            Divider()
            Toggle(L("Include Tool Calls"), isOn: $withTools)
        } label: {
            Label(L("Save Chat"), systemImage: "square.and.arrow.down")
        }
        .disabled(working || store.selection == nil || store.chatActions.export == nil || store.transcript.messages.isEmpty)
        .help(L("Save this chat as a file"))
    }

    private func save(_ format: ChatExport.Format) {
        guard let read = store.chatActions.export else { return }
        working = true
        let tools = withTools
        Task { @MainActor in
            defer { working = false }
            guard let export = await read(tools) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = export.fileName(format)
            panel.allowedContentTypes = [format == .json ? .json : UTType(filenameExtension: "md") ?? .plainText]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try export.data(format).write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert()
                alert.messageText = L("The file could not be saved.")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}
