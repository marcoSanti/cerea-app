#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Leaving a changed file asks first: save, discard or stay, as in the web interface, which saves
/// only when the user says so.
@MainActor
@Observable
public final class LeaveQuestion {
    public private(set) var asking = false
    @ObservationIgnored private var waiting: (edit: FileEdit, then: @MainActor () -> Void)?

    /// Counts what is asked and forgotten: a save only goes on if nothing came between.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var reshowing = false

    public nonisolated init() {}

    /// True: go on now. False: the question is up, and `then` runs once the user saved or
    /// discarded. A later place to go takes the place of an earlier one.
    public func ask(_ edit: FileEdit?, then: @escaping @MainActor () -> Void) -> Bool {
        turn += 1
        guard let edit else { return true }
        // What is still being typed counts.
        edit.content.commit()
        guard edit.unsaved else { return true }
        waiting = (edit, then)
        if asking {
            // The view may have dropped the dialog without an answer: it is put up anew.
            asking = false
            reshowing = true
            Task {
                reshowing = false
                if waiting != nil { asking = true }
            }
        } else if !reshowing {
            asking = true
        }
        return false
    }

    private func take() -> (edit: FileEdit, then: @MainActor () -> Void)? {
        defer { waiting = nil }
        asking = false
        return waiting
    }

    /// Saves, then goes on. A save that fails leaves the user where the file is, and so does
    /// anything else the user did while it was saved.
    @discardableResult
    public func save() -> Task<Bool, Never> {
        guard let taken = take() else { return Task { false } }
        let before = turn
        return Task {
            guard await taken.edit.save() else { return false }
            if turn == before { taken.then() }
            return true
        }
    }

    /// Throws the changes away, then goes on.
    public func discard() {
        guard let taken = take() else { return }
        taken.edit.discard()
        taken.then()
    }

    public func cancel() { _ = take() }

    /// The file was taken away meanwhile: there is nothing to ask about it.
    public func forget(_ edit: FileEdit) {
        turn += 1
        if waiting?.edit === edit { cancel() }
    }
}
#endif
