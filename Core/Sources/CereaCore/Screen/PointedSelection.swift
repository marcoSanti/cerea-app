/// Which parts of a transcript have selectable text. SwiftUI gives each selectable text an AppKit view,
/// and every turn of a scroll goes through all of them, so text is selectable only where the user is about
/// to select: in the part the pointer is over, and in the one last pressed, which may hold a selection.
/// Never in more than these two.
public struct PointedSelection<ID: Hashable> {
    /// The part the pointer is over, selectable or not.
    public private(set) var under: ID?
    /// The one made selectable because the pointer came to it.
    public private(set) var pointed: ID?
    /// The one pressed last: it keeps its selection until another part is pressed.
    public private(set) var held: ID?
    /// What comes under the pointer now was moved there, not pointed at.
    public private(set) var scrolling = false

    public init() {}

    public var selectable: Set<ID> { Set([pointed, held].compactMap { $0 }) }

    /// The pointer is over `id`: it moved there, or the part moved under it.
    public mutating func entered(_ id: ID) {
        under = id
        if !scrolling { pointed = id }
    }

    /// What a scroll moves away stays as it is until the pointer moves: turning it costs a frame.
    public mutating func left(_ id: ID) {
        if under == id { under = nil }
        if pointed == id, !scrolling { pointed = nil }
    }

    public mutating func scrolled() { scrolling = true }

    /// The pointer itself moved: a scroll before it is over.
    public mutating func moved() {
        scrolling = false
        pointed = under
    }

    /// A button went down, on the part under the pointer or on none. It also ends a scroll. On none
    /// (a Copy button, the sidebar, the toolbar) the selection stays.
    public mutating func pressed() {
        moved()
        if let under { held = under }
    }

    /// The part is no longer shown. A held one keeps its place: a lazy row comes back.
    public mutating func gone(_ id: ID) {
        if under == id { under = nil }
        if pointed == id { pointed = nil }
    }

    /// How a long text is divided into parts, by the bytes of its blocks: up to four blocks, or fewer
    /// when they are long. A text that grows at its end keeps the parts it has.
    public static func parts(of weights: [Int]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0, weight = 0
        for (index, each) in weights.enumerated() {
            if index > start, index - start >= 4 || weight + each > 1200 {
                out.append(start..<index)
                (start, weight) = (index, 0)
            }
            weight += each
        }
        if start < weights.count { out.append(start..<weights.count) }
        return out
    }
}
