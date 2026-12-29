import Foundation

/// Whether a transcript follows new text. It follows while the user is at the bottom, stops only when
/// a user moves it up (or content that is not being written makes it longer, such as a fold they
/// opened), and starts again when they come back.
public struct StickToBottom: Equatable, Sendable {
    public private(set) var following = true
    /// Whether to offer "Jump to latest".
    public private(set) var showsJump = false
    private var lastOffset: Double = 0
    private var lastMaxOffset: Double = 0
    private var lastContent: Double = -1
    private var lastViewport: Double = -1
    /// How close to the end still counts as being there.
    public var slack: Double

    public init(slack: Double = 24) { self.slack = slack }

    /// The view moved, or its content or size changed. `offset` is how far down it is scrolled.
    /// Returns the offset to scroll to, when the view has to be moved to keep following.
    /// `byUser` says a user is moving it (trackpad, wheel, key, scroller, VoiceOver); then nothing is
    /// moved under their hand. `grows` says longer content is new text to follow (a reply being
    /// written, a message just sent, a chat just opened, a window or text size that changed).
    /// `going` says the view is on its way to a message: it follows nothing until it is there, also
    /// when it still is at the end and something else, such as a new window size, has it looked at.
    public mutating func observe(offset: Double, content: Double, viewport: Double, byUser: Bool = false, grows: Bool = true,
                                 going: Bool = false) -> Double? {
        let longer = lastContent >= 0 && content > lastContent + 0.5 && abs(viewport - lastViewport) <= 0.5
        lastContent = content
        lastViewport = viewport
        let maxOffset = max(0, content - viewport)
        let distance = maxOffset - offset
        if going && !byUser {
            following = false
        } else if byUser {
            // Any move up, however small; not one that only follows content getting shorter.
            if offset < lastOffset - 0.5 && offset < min(lastOffset, maxOffset) - 0.5 { following = false }
            else if offset > lastOffset + 0.5 && distance <= slack { following = true }
            else if distance <= 0.5 { following = true }
        } else if distance <= 0.5 {
            following = true
        } else if longer && !grows {
            following = false
        }
        lastOffset = offset
        lastMaxOffset = maxOffset
        showsJump = !following && distance > max(slack, viewport * 0.25)
        // Past the end too: rows measured shorter can leave the view over blank space.
        guard following, !byUser, abs(distance) > 0.5 else { return nil }
        return maxOffset
    }

    /// Where a scroll this asked for really ended: a view still laying out can stop it short, and
    /// that must not look like the user going up.
    public mutating func moved(to offset: Double) {
        lastOffset = offset
    }

    /// The user asked for the latest, or sent a message.
    public mutating func jump() -> Double {
        following = true
        showsJump = false
        return lastMaxOffset
    }

    /// Stay where the view is (earlier messages are being added above).
    public mutating func hold() { following = false }

    /// The scrolls to a message are done. It may be the last one: then the view follows from here, also
    /// when a line or so of a reply that is being `written` came since. Otherwise a message just above
    /// the end stays where it was put, its first line in view.
    public mutating func arrived(offset: Double, content: Double, viewport: Double, written: Bool) {
        following = max(0, content - viewport) - offset <= (written ? slack : 0.5)
    }

    /// Something that needs the user, `top` down the content and `height` tall. One taller than the
    /// view shows its top first: returns where to scroll, or nil to leave the view as it is.
    public mutating func reveal(top: Double, height: Double, content: Double, viewport: Double) -> Double? {
        guard height + 16 > viewport else { return nil }
        following = false
        showsJump = false
        return max(0, min(top - 8, content - viewport))
    }
}
