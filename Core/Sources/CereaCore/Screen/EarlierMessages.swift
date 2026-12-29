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

    /// Whether a step keeps the view by its distance from the end of the content (`PlaceFromEnd`). Not
    /// where the rows are lazy, whose heights are estimates, nor while a reply grows below or a message
    /// is gone to (`going`): the view is then put back by the message that was first, which costs more,
    /// so the steps are larger (`TranscriptWindow.largeStep`). `listed`: messages listed after the step.
    public static func keepsFromEnd(listed: Int, lazyAbove: Int, live: Bool, going: Bool) -> Bool {
        listed <= lazyAbove && !live && !going
    }

    /// How long after a click or a key no step is laid out, seconds: what it opens settles first, and
    /// its height is not taken for that of older messages.
    public static let afterAct = 0.4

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
    /// The height the step is there for has come.
    public private(set) var arrived = false
    private var acted = false
    /// Nothing more is to be kept: the next change of height is something else's.
    public var done: Bool { arrived && acted }

    /// A view that shows all of a short content is at its end, and stays there.
    public init(content: Double, offset: Double, viewport: Double = 0) {
        self.content = content
        fromEnd = max(viewport, content - offset)
    }

    /// The user clicked or typed, and what follows may be what that opens. Returns whether the place
    /// is to be dropped at once: else after the first change of height, which is still the step's.
    public mutating func userActed() -> Bool {
        acted = true
        return arrived
    }

    /// The content or the view moved. Returns where to scroll to, when the content's height changed.
    public mutating func observe(content now: Double, offset: Double) -> Double? {
        guard abs(now - content) > 0.5 else {
            fromEnd = now - offset
            return nil
        }
        content = now
        arrived = true
        return max(0, now - fromEnd)
    }
}
