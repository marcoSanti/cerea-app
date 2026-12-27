/// When a transcript lays out, or asks for, older messages by itself, a step at a time and ahead of
/// need: a step costs up to some hundred milliseconds, which is felt in the middle of a scroll and
/// not while the view is still. There are more, and none are on their way; after a failure only the
/// button does.
public enum EarlierMessages {
    /// How many screens of messages are kept ready above the view, and no more: each one laid out makes
    /// every turn of a scroll dearer, so a long chat is never laid out further than the user has come.
    public static let ready = 4.0
    /// Under a moving hand a step waits until this few are left.
    public static let readyMoving = 2.5
    /// While a reply is written, or a chat has just been opened, only what is about to be seen.
    public static let readyNeeded = 1.0

    /// `moving`: a user's hand is on the view. `waits`: a reply is written or the chat has just opened.
    public static func wanted(offset: Double, viewport: Double, more: Bool, loading: Bool, failed: Bool,
                              moving: Bool = false, waits: Bool = false) -> Bool {
        let screens = waits ? readyNeeded : moving ? readyMoving : ready
        return more && !loading && !failed && viewport > 0 && offset <= viewport * screens
    }

    /// Between one step and the next, seconds: the run loop takes its events, and what was put above
    /// is laid out before the view is measured again.
    public static func pause(moving: Bool) -> Double { moving ? 0.03 : 0.1 }

    /// Where to scroll to once older messages are above `first`, which stood `first - offset` down the
    /// view before: `moved` is where it stands now.
    public static func kept(moved: Double, first: Double, offset: Double) -> Double {
        max(0, moved - (first - offset))
    }
}

/// Keeps the view where it is while messages are put above it, counted from the end of the content,
/// which they don't move. It follows the view as the user scrolls on, and is undone by the change of
/// height it is there for, in the same turn of the layout: nothing is drawn elsewhere first.
public struct PlaceFromEnd: Equatable, Sendable {
    public private(set) var content: Double
    private var fromEnd: Double

    public init(content: Double, offset: Double) {
        self.content = content
        fromEnd = content - offset
    }

    /// The content or the view moved. Returns where to scroll to, when the content's height changed.
    public mutating func observe(content now: Double, offset: Double) -> Double? {
        guard abs(now - content) > 0.5 else {
            fromEnd = now - offset
            return nil
        }
        content = now
        return max(0, now - fromEnd)
    }
}
