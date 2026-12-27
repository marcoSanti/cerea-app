/// Where the user has been in the window, for Back and Forward.
public struct VisitHistory<Place: Equatable> {
    public private(set) var current: Place
    private var back: [Place] = []
    private var forward: [Place] = []
    private static var limit: Int { 50 }

    public init(_ current: Place) { self.current = current }

    /// `from` is what is shown, as for `goBack`: what was deleted may have left the place before it.
    public func canGoBack(from: Place) -> Bool { back.contains { $0 != from } }
    public func canGoForward(from: Place) -> Bool { forward.contains { $0 != from } }

    /// The user goes to `place`. `from` is what is really shown, which may have changed without them: a
    /// new chat got its id, or what was open was deleted.
    public mutating func visit(_ place: Place, from: Place? = nil) {
        if let from { settle(on: from) }
        guard place != current else { return }
        back.append(current)
        if back.count > Self.limit { back.removeFirst() }
        forward = []
        current = place
    }

    /// The place to show, or nil when there is none.
    public mutating func goBack(from: Place) -> Place? {
        settle(on: from)
        guard let place = back.popLast() else { return nil }
        forward.append(current)
        current = place
        return place
    }

    public mutating func goForward(from: Place) -> Place? {
        settle(on: from)
        guard let place = forward.popLast() else { return nil }
        back.append(current)
        current = place
        return place
    }

    /// What was deleted is not gone back to.
    public mutating func forget(_ place: Place) {
        back.removeAll { $0 == place }
        forward.removeAll { $0 == place }
        tidy()
    }

    /// A new chat got its id.
    public mutating func rename(_ old: Place, to new: Place) {
        back = back.map { $0 == old ? new : $0 }
        forward = forward.map { $0 == old ? new : $0 }
        if current == old { current = new }
        tidy()
    }

    private mutating func settle(on place: Place) {
        current = place
        tidy()
    }

    /// A step always leads somewhere else.
    private mutating func tidy() {
        func steps(_ places: [Place]) -> [Place] {
            var out: [Place] = []
            for place in places where out.last != place { out.append(place) }
            if out.last == current { out.removeLast() }
            return out
        }
        back = steps(back)
        forward = steps(forward)
    }
}
