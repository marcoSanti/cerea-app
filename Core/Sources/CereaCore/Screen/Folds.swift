/// What the user has opened or closed in a transcript, by the place of the fold. Kept by the window
/// and not by the fold: a long chat is laid out again, and its rows made anew.
public struct Folds: Equatable, Sendable {
    private var chosen: [String: Bool] = [:]

    public init() {}

    public subscript(place: String, otherwise startsOpen: Bool) -> Bool {
        get { chosen[place] ?? startsOpen }
        set { chosen[place] = newValue }
    }
}
