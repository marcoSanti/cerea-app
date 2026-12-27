/// Which texts of a transcript can be selected. SwiftUI gives each selectable text an AppKit view, and
/// every turn of a scroll goes through all of them, so a text is selectable only where the user is about
/// to select: the one the pointer is over, and the one last pressed, which may hold a selection. Never
/// more than these two.
public struct PointedSelection<ID: Hashable> {
    /// The text the pointer is over, selectable or not.
    public private(set) var under: ID?
    /// The one made selectable because the pointer came to it.
    public private(set) var pointed: ID?
    /// The one pressed last: it keeps its selection until another text is pressed.
    public private(set) var held: ID?
    /// What comes under the pointer now was moved there, not pointed at.
    public private(set) var scrolling = false

    public init() {}

    public var selectable: Set<ID> { Set([pointed, held].compactMap { $0 }) }

    /// The pointer is over `id`: it moved there, or the text moved under it.
    public mutating func entered(_ id: ID) {
        under = id
        if !scrolling { pointed = id }
    }

    public mutating func left(_ id: ID) {
        if under == id { under = nil }
        if pointed == id { pointed = nil }
    }

    /// The pointer itself moved.
    public mutating func moved() { settled() }

    public mutating func scrolled() { scrolling = true }

    /// The view is still again.
    public mutating func settled() {
        scrolling = false
        pointed = under
    }

    /// A button went down, on the text under the pointer or on none. It also ends a scroll. On none
    /// (a Copy button, the sidebar, the toolbar) the selection stays.
    public mutating func pressed() {
        settled()
        if let under { held = under }
    }

    /// The text is no longer shown. A held one keeps its place: a lazy row comes back.
    public mutating func gone(_ id: ID) { left(id) }
}
