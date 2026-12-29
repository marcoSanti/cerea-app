import AppKit
import CereaCore
import Foundation

/// What the side panel holds of a chat.
enum PanelContent: Equatable {
    /// `version` nil follows the latest.
    case artifact(String, version: ArtifactPick?)
    /// A file a tool made, by its name; `version` nil follows the latest.
    case file(String, version: String?)
    case attached(LiveFile)
    /// A file a coding agent showed, of a session in the folder `workspace`.
    case shown(PresentedFile, AgentRef, workspace: String)
    /// Everything the chat holds.
    case list
    /// A helper's or a background task's transcript, opened from the list.
    case work(ShownWork, title: String)
    /// A card that is not one of the open chat's items, as of a session.
    case loose(ArtifactState)

    /// Two versions of one artifact or file are one thing.
    func shows(sameAs other: PanelContent) -> Bool {
        switch (self, other) {
        case (.artifact(let a, _), .artifact(let b, _)): a == b
        case (.file(let a, _), .file(let b, _)): a == b
        default: self == other
        }
    }
}

/// Whether what a dialog waits with is over.
@MainActor private final class Finished {
    var done = false
}

@MainActor extension MacStore {
    /// The server has the calls for documents, tables, slides and file versions.
    var documentCalls: Bool { samplePanel || (pages?.revision ?? 0) >= 2 }

    func offers(_ feature: String) -> Bool { documentCalls && (samplePanel || pages?.has(feature) == true) }

    /// The server draws Office files as PDF.
    var offersPreviews: Bool { samplePanel || pages?.has("serverPreviews") == true }

    /// Shows this in the panel. A changed file asks first; the edit of a document is saved, and
    /// where that fails the user is asked.
    func present(_ content: PanelContent?) {
        guard content != panel, mayLeaveFile({ [weak self] in self?.present(content) }) else { return }
        let document = editor.flatMap { $0.dirty ? $0 : nil }
        guard let document else {
            panel = content
            return
        }
        // What the answer is for: it may come after the chat or the session changed.
        let chat = selection, session = openHead?.ref
        Task {
            let saved = await document.save()
            guard editor === document, selection == chat, openHead?.ref == session else { return }
            if saved {
                panel = content
            } else {
                panelAfterDiscard = content
                discardAsked = true
            }
        }
    }

    func discardEdits() {
        endEditing(saving: false)
        discardAsked = false
        panel = panelAfterDiscard
        panelAfterDiscard = nil
    }

    /// The card of an artifact, in the chat or in a session.
    func show(_ card: ArtifactState) {
        let artifact = card.identifier.isEmpty ? nil : transcript.items.artifact(card.identifier)
        // By its content too: a session can name an artifact as the chat does.
        if openHead == nil, let artifact, let version = artifact.version(card.version), version.content == card.content {
            present(.artifact(artifact.identifier, version: artifact.pick(card.version)))
        } else if openHead == nil, !card.identifier.isEmpty, transcript.items.awaitsHistory(card.version) {
            // The panel reads the earlier messages, which hold what it changes, and then shows the card's own.
            present(.artifact(card.identifier, version: nil))
            awaitedCard = AwaitedCard(id: card.id, artifact: card.identifier)
        } else {
            present(.loose(card))
        }
    }

    /// The card opened before its history was there, once that has come.
    var arrivedCard: ArtifactState? {
        guard let awaitedCard else { return nil }
        for message in transcript.messages.reversed() {
            for case .artifact(let card) in message.blocks where card.id == awaitedCard.id {
                return transcript.items.awaitsHistory(card.version) ? nil : card
            }
        }
        return nil
    }

    func showArrived(_ card: ArtifactState) {
        guard awaitedCard?.id == card.id else { return }
        awaitedCard = nil
        // Unless the user went on to something else.
        if case .artifact(card.identifier, nil)? = panel, editor == nil { show(card) }
    }

    /// A file of a message: one a tool made opens with its versions.
    func openFile(_ file: LiveFile) {
        if let ref = file.ref {
            for made in transcript.items.files {
                if let version = made.versions.first(where: { $0.versionID == ref.versionID && $0.fileID == ref.fileID }) {
                    present(.file(made.name, version: version.id == made.latest.id ? nil : version.id))
                    return
                }
            }
        }
        present(.attached(file))
    }

    func open(_ item: ChatItem) {
        switch item {
        case .artifact(let identifier): present(.artifact(identifier, version: nil))
        case .file(let name): present(.file(name, version: nil))
        }
    }
}

extension MacStore {
    /// The hand edit of a document or a table starts, in the panel.
    @MainActor func startEditing(_ identifier: String) {
        guard let latest = transcript.items.editable(identifier), let chat = transcript.chat else { return }
        #if DEBUG
        if samplePanel {
            editor = DocumentEditor(sample: identifier, version: latest)
            return
        }
        #endif
        guard let context = pages else { return }
        let editor = DocumentEditor(context, conversation: chat, identifier: identifier, version: latest,
                                    leaf: transcript.leaf)
        let actions = self.actions
        editor.changed = { actions.reread() }
        self.editor = editor
        editor.start()
    }

    /// As `hasUnsavedEdits`, also where the formatted editor may hold a key just typed: it is asked.
    @MainActor var mayHaveUnsavedEdits: Bool { hasUnsavedEdits || editor?.collect != nil }

    /// Ends the edit in the panel. `saving` true saves a document, and keeps what cannot be saved
    /// for when it is opened again; a changed file is only kept, never sent.
    func endEditing(saving: Bool) {
        // The store is the window's: all that changes it is on the main thread.
        MainActor.assumeIsolated {
            endFileEdit(saving: saving)
            guard let editor else { return }
            // While the cell it is typed in is still there.
            if saving { editor.takePending() }
            self.editor = nil
            discardAsked = false
            if saving {
                let left = unsavedEdits.leave(editor)
                Task { @MainActor in
                    if !(await left.value) {
                        hint = editor.lostWords ? L("Some of the last words you typed may be missing. Check the text.")
                            : L("Your edits couldn't be saved. They are kept until you open the document again.")
                    } else if editor.pictureProblem != nil {
                        hint = L("A picture could not be added to the document.")
                    }
                }
            } else {
                editor.pending = nil
                Task { @MainActor in _ = await editor.close(saving: false) }
            }
        }
    }

    /// The same for a changed file. It is taken away without a question here, so what is not
    /// saved is kept as it is: a file is only saved when the user says so.
    @MainActor private func endFileEdit(saving: Bool) {
        guard let edit = fileEdit else { return }
        if saving { edit.content.commit() }
        leaving.forget(edit)
        fileEdit = nil
        discardAsked = false
        if !saving { return edit.discard() }
        guard edit.unsaved else { return }
        unsavedEdits.keep(edit)
        let deleted = actions.chatDeleted(edit.target.conversation)
        // After what a change of the chat clears, and after a save that is under way.
        Task { @MainActor in
            await edit.finishSaving()
            guard edit.unsaved else { return }
            hint = deleted ? L("The chat was deleted. Your changes to the PDF are not saved.")
                : L("Your changes to the PDF are not saved. Open the file again to save them.")
        }
    }

    /// "Stop editing": what is not saved is thrown away.
    @MainActor func stopFileEdit() { endFileEdit(saving: false) }

    /// An attached file that was saved is a file of the chat from then on: the panel shows it as
    /// that, and the edit goes on.
    @MainActor func showSaved(_ name: String) {
        guard let edit = fileEdit, case .attached? = panel else { return }
        edit.listedAs(name)
        keepingEdit = true
        panel = .file(name, version: nil)
        keepingEdit = false
    }

    /// An edit kept for the document now shown goes on.
    func resumeEditing() {
        MainActor.assumeIsolated {
            resumeFileEdit()
            guard editor == nil, case .artifact(let identifier, nil)? = panel, let chat = transcript.chat,
                  let context = pages,
                  let kept = unsavedEdits.take(conversation: chat, identifier: identifier, context: context) else { return }
            editor = kept
            kept.start()
        }
    }

    @MainActor private func resumeFileEdit() {
        let name: String? = switch panel {
        case .file(let name, nil)?: name
        case .attached(let file)?: file.name
        default: nil
        }
        guard fileEdit == nil, let name, let chat = transcript.chat, let context = pages else { return }
        fileEdit = unsavedEdits.takeFile(conversation: chat, name: name, context: context)
    }

    /// The same account signed in again: the edit on screen, those kept and the files with typed
    /// words are saved with the new sign-in.
    @MainActor func rebindEdits(_ context: PageContext) {
        editor?.rebind(context)
        fileEdit?.rebind(context)
        unsavedEdits.rebind(context)
        code.rebindFiles(context)
    }

    /// Edits of documents, and of files on a computer.
    @MainActor var hasUnsavedEdits: Bool {
        // What is still being typed in a field of a PDF counts.
        fileEdit?.content.commit()
        return editor?.dirty == true || fileEdit?.unsaved == true || unsavedEdits.hasUnsaved || code.hasUnsavedFiles
    }

    @MainActor func discardAllEdits() {
        unsavedEdits.discardAll()
        code.discardFiles()
        endEditing(saving: false)
    }

    /// Before something that would lose edits: saves them, and asks when that fails. False when
    /// the user would rather not go on. `keeping`: what comes next can be given up, so what could
    /// not be saved stays.
    @MainActor func settleEdits(goOn: String, keeping: Bool = false) async -> Bool {
        // What the formatted editor still holds comes first.
        let edited = editor, losses = editor?.losses
        await editor?.collectPending()
        // Words found lost just now are said before anything goes on.
        if let edited, edited.losses != losses {
            let alert = NSAlert()
            alert.messageText = L("Some of the last words you typed may be missing. Check the text.")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: goOn).hasDestructiveAction = true
            guard await answer(alert) == .alertSecondButtonReturn else { return false }
        }
        guard hasUnsavedEdits else { return true }
        leaving.cancel()
        // A changed file is saved only when the user says so.
        let open = fileEdit.flatMap { $0.unsaved ? $0 : nil }
        var filesSaved = true, discarding = false
        if open != nil || !unsavedEdits.unsavedFiles.isEmpty {
            let alert = NSAlert()
            alert.messageText = L("A PDF has changes that are not saved.")
            alert.informativeText = L("Save them as a new version of the file?")
            alert.addButton(withTitle: L("Save"))
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Discard")).hasDestructiveAction = true
            switch await answer(alert) {
            case .alertFirstButtonReturn: filesSaved = await saveFiles(open)
            case .alertThirdButtonReturn: discarding = true
            default: return false
            }
        }
        let saving = Task { @MainActor () -> Bool in
            var saved = true
            if let editor, editor.dirty { saved = await editor.save() }
            let others = await unsavedEdits.saveAll()
            let files = await code.saveFiles()
            return saved && others && files
        }
        // A server that does not answer does not hold this up for ever.
        let patience = Task {
            try? await Task.sleep(for: .seconds(10))
            saving.cancel()
        }
        let others = await saving.value
        patience.cancel()
        // Changed files are thrown away only once it is sure that the app goes on.
        if others && filesSaved {
            if discarding { discardFiles(open) }
            return true
        }
        let alert = NSAlert()
        alert.messageText = L("Your edits couldn't be saved.")
        alert.informativeText = keeping ? L("If you sign in as another user, they are lost.")
            : L("If you go on, they are lost.")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: goOn).hasDestructiveAction = true
        guard await answer(alert) == .alertSecondButtonReturn else { return false }
        if !keeping {
            discardAllEdits()
        } else if discarding {
            discardFiles(open)
        }
        return true
    }

    @MainActor private func discardFiles(_ open: FileEdit?) {
        unsavedEdits.discardFiles()
        if open != nil { stopFileEdit() }
    }

    /// Saves the changed files, which may be large: with longer to go than a document, and "Saving…"
    /// with a way to give up.
    @MainActor private func saveFiles(_ open: FileEdit?) async -> Bool {
        let work = Task { @MainActor () -> Bool in
            var saved = true
            if let open { saved = await open.save() }
            let kept = await unsavedEdits.saveFiles()
            return saved && kept
        }
        let patience = Task {
            try? await Task.sleep(for: .seconds(180))
            work.cancel()
        }
        let finished = Finished()
        let alert = NSAlert()
        alert.messageText = L("Saving…")
        let bar = NSProgressIndicator(frame: CGRect(x: 0, y: 0, width: 220, height: 16))
        bar.style = .bar
        bar.isIndeterminate = true
        bar.startAnimation(nil)
        alert.accessoryView = bar
        alert.addButton(withTitle: L("Cancel"))
        Task { @MainActor in
            // A quick save shows nothing.
            try? await Task.sleep(for: .milliseconds(500))
            guard !finished.done else { return }
            if await answer(alert, unless: finished) == .alertFirstButtonReturn, !finished.done { work.cancel() }
        }
        let saved = await work.value
        finished.done = true
        patience.cancel()
        if let parent = alert.window.sheetParent {
            parent.endSheet(alert.window)
        } else if NSApp.modalWindow === alert.window {
            NSApp.stopModal(withCode: .abort)
            // The modal loop looks at the code only after an event.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: true)
            }
        }
        return saved
    }

    /// Asks without holding the main actor, so that replies and the editor's heartbeats go on: on
    /// the window as a sheet, or in a dialog of its own where there is none. Also while the app
    /// waits to quit.
    @MainActor private func answer(_ alert: NSAlert, unless: Finished? = nil) async -> NSApplication.ModalResponse {
        // A hidden app would ask where nobody sees it.
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        let window = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
            .first { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil && $0.sheetParent == nil }
        return await withCheckedContinuation { (waiting: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            if let window {
                alert.beginSheetModal(for: window) { waiting.resume(returning: $0) }
            } else {
                // Run from the run loop, not from a task of the main actor's: it would stop the others.
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        waiting.resume(returning: unless?.done == true ? .abort : alert.runModal())
                    }
                }
            }
        }
    }

    /// The panel's item, when it is one of the chat's.
    var panelItem: ChatItem? {
        switch panel {
        case .artifact(let identifier, _): .artifact(identifier)
        case .file(let name, _): .file(name)
        default: nil
        }
    }

    /// A new artifact opens beside the chat while it is written, as on the web: not over an edit,
    /// a session, a page or the link just made for another one, and not where it would cover the chat.
    func openNewArtifact() {
        let allowed = editor == nil && fileEdit == nil && page == nil && sharing == nil && openHead == nil && besideHead == nil && roomForPanel
        if let identifier = autoOpen.next(transcript.items, allowed: allowed) {
            panel = .artifact(identifier, version: nil)
        }
    }
}
