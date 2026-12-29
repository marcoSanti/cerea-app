import AppKit
import CereaCore
import SwiftUI

/// A document or a table while the user edits it. Saving makes a new version.
struct EditPane: View {
    let store: MacStore
    @Bindable var editor: DocumentEditor
    /// The newest version of the chat, which the assistant may have written meanwhile.
    let latest: ArtifactVersion
    @State private var mode = Mode.formatted
    /// Why the formatted editor can't be used, once that is known.
    @State private var unavailable: String? = nil
    @State private var confirmCancel = false

    /// How a document is edited: as it reads, or its Markdown. `preview` is offered only where the
    /// formatted editor can't be used.
    private enum Mode { case formatted, source, preview }

    private var locked: Bool { editor.held || editor.state == .locked }
    private var saving: Bool { editor.state == .saving }
    private var formatted: Bool { editor.kind == .markdown && unavailable == nil && mode == .formatted }

    var body: some View {
        VStack(spacing: 0) {
            Flow(spacing: 8) {
                if editor.kind == .markdown { modes }
                Button(L("Save")) {
                    commit()
                    Task { await editor.save() }
                }
                    .disabled(!editor.dirty || saving || locked || editor.state == .conflict)
                    .keyboardShortcut("s", modifiers: .command)
                Button(L("Done")) { done() }.disabled(saving || editor.state == .conflict || editor.adding > 0)
                Button(L("Cancel")) { if editor.dirty { confirmCancel = true } else { store.endEditing(saving: false) } }
                Text(saving ? L("Saving…") : editor.dirty ? L("Not saved") : L("Saved"))
                    .textFont(11).foregroundStyle(Color.inkFaint).fixedSize().frame(height: 22)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            notes
            if editor.kind == .markdown, let unavailable { PanelNote(text: unavailable) }
            Divider()
            text.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: settled) { _, latest in if let latest { editor.follow(latest, leaf: store.transcript.leaf) } }
        // Nothing is typed into while it is locked.
        .onChange(of: locked) { _, locked in if locked { NSApp.keyWindow?.makeFirstResponder(nil) } }
        .onAppear { if let settled { editor.follow(settled, leaf: store.transcript.leaf) } }
        .confirmationDialog(L("Discard your edits?"), isPresented: $confirmCancel) {
            Button(L("Discard"), role: .destructive) { store.endEditing(saving: false) }
        } message: {
            Text(L("What you saved before stays."))
        }
    }

    @ViewBuilder private var modes: some View {
        if unavailable == nil {
            Picker(L("View"), selection: chosen) {
                Text(L("Formatted")).tag(Mode.formatted)
                Text(L("Markdown")).tag(Mode.source)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        } else {
            Picker(L("View"), selection: chosen) {
                Text(L("Write")).tag(Mode.source)
                Text(L("Preview")).tag(Mode.preview)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    /// The other view shows the text only once it holds what was typed in this one.
    private var chosen: Binding<Mode> {
        Binding(get: { mode }, set: { next in
            Task { @MainActor in
                await editor.collectPending()
                // Words that have not arrived would be left behind: the view stays, and says so.
                if formatted, editor.holding {
                    editor.unread = true
                } else {
                    mode = next
                }
            }
        })
    }

    /// Ends what is being typed in a field. The formatted editor keeps the keyboard: a save asks it.
    private func commit() {
        if !formatted { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    /// The latest version once its number can be compared with the editor's: with earlier messages
    /// missing it counts fewer.
    private var settled: ArtifactVersion? { store.transcript.items.whole ? latest : nil }

    @ViewBuilder private var notes: some View {
        switch editor.state {
        case .conflict:
            PanelNote(text: L("This was changed while you were editing."), symbol: "exclamationmark.triangle") {
                copyMine
                Button(L("Keep My Text")) { editor.keepMine(on: latest, leaf: store.transcript.leaf) }.controlSize(.small)
                    .disabled(settled == nil || locked || latest.number <= editor.base || !latest.complete || latest.partial)
                Button(L("Take the New Version")) {
                    editor.keepMine(on: latest, leaf: store.transcript.leaf)
                    editor.holding = false
                    editor.text = latest.content
                }
                .controlSize(.small)
                .disabled(settled == nil || locked || latest.number <= editor.base || !latest.complete || latest.partial)
            }
        case .failed(let problem):
            PanelNote(text: L("Not saved: \(LiveMapping.words(problem))"), symbol: "exclamationmark.triangle") {
                copyMine
                Button(L("Try Again")) { Task { await editor.save() } }.controlSize(.small)
            }
        default: EmptyView()
        }
        if editor.holding, editor.overLong {
            PanelNote(text: L("The document is too long to take from the formatted editor, so what you typed last is not saved. Make it shorter."),
                      symbol: "exclamationmark.triangle") {
                Button(L("Go On Without Them")) { editor.goOnWithoutHeld() }.controlSize(.small)
            }
        } else if editor.holding, editor.unread {
            PanelNote(text: L("The words you typed last have not arrived from the formatted editor, so they are not saved. Try again."),
                      symbol: "exclamationmark.triangle") {
                Button(L("Go On Without Them")) { editor.goOnWithoutHeld() }.controlSize(.small)
            }
        }
        if editor.lostWords {
            PanelNote(text: L("Some of the last words you typed may be missing. Check the text."),
                      symbol: "exclamationmark.triangle") {
                Button(L("Dismiss")) { editor.lostWords = false }.controlSize(.small)
            }
        }
        if locked {
            PanelNote(text: L("The assistant is writing. You can edit again when it has finished."), symbol: "lock")
        }
    }

    private var copyMine: some View {
        Button(L("Copy My Text")) {
            Task { @MainActor in
                await editor.collectPending()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(editor.text, forType: .string)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var text: some View {
        if editor.kind == .table {
            TableGrid(csv: editor.text, edit: locked ? nil : { editor.text = $0 }, typing: { editor.pending = $0 })
        } else if formatted {
            FormattedEditorView(store: store, editor: editor, locked: locked) { why in
                unavailable = why
                mode = .source
            }
        } else if mode == .preview {
            DocumentPreview(store: store, markdown: editor.text)
        } else {
            MarkdownEditorView(store: store, editor: editor, locked: locked)
        }
    }

    private func done() {
        // A cell still being typed in is taken first.
        commit()
        Task {
            if await editor.save() { store.endEditing(saving: true) }
        }
    }
}
