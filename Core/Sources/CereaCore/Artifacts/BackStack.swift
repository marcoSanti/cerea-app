/// What a panel showed before, for its Back button.
public struct BackStack<Item: Equatable> {
    public private(set) var items: [Item] = []
    private static var limit: Int { 20 }

    public init() {}

    public var last: Item? { items.last }

    /// The panel goes from one thing to another. Nil: it closes, and what was before is forgotten.
    /// `same` says that both are one thing, as two versions of an artifact: nothing is left then.
    public mutating func note(from: Item?, to: Item?, same: (Item, Item) -> Bool) {
        guard let to else { return items = [] }
        // Going to what was shown just before is going back, however it was asked for.
        if let last = items.last, same(last, to) { return _ = items.removeLast() }
        guard let from, !same(from, to) else { return }
        items.append(from)
        if items.count > Self.limit { items.removeFirst() }
    }
}
