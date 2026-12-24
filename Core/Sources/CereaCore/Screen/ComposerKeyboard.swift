/// Whether the message field may take the keyboard. With macOS "Keyboard navigation" on, the window
/// gives it to a button on its own, which must not be taken for the user's choice.
public struct ComposerKeyboard: Equatable, Sendable {
    /// Nothing the user did on this screen yet: whatever has the keyboard, the window chose it.
    private var windowChose = true
    /// The field is due the keyboard: asked for, or the field that had it was replaced.
    private var due = false
    /// The keyboard was put elsewhere on purpose: the sidebar, the search, a title being edited.
    private var elsewhere = false

    public init() {}

    /// The signed-in screen is new, as at launch.
    public mutating func screenAppeared() { self = ComposerKeyboard() }

    /// A key or a click.
    public mutating func userActed() {
        windowChose = false
        due = false
        elsewhere = false
    }

    /// Search, rename or a chat chosen in the sidebar.
    public mutating func wentElsewhere() {
        userActed()
        elsewhere = true
    }

    /// New Chat, or another command that means typing.
    public mutating func asked() {
        due = true
        elsewhere = false
    }

    /// The field has the keyboard.
    public mutating func taken() { due = false }

    /// The field is being removed, `focused` when it has the keyboard: its successor gets it.
    public mutating func fieldLeft(focused: Bool) {
        if focused && !elsewhere { due = true }
    }

    /// A field has come into the window. `free` when nothing has the keyboard.
    public func takesOnAppearing(free: Bool) -> Bool { !elsewhere && (free || windowChose || due) }

    /// The keyboard moved while the field is in the window.
    public var takesAfterMove: Bool { !elsewhere && (windowChose || due) }
}
