/// What of a transcript is laid out, to tell new content, which a view at the end follows, from older
/// messages put above, which leave the view where it is.
public struct TranscriptStamp: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var id: String
        public var blocks: Int
        /// Those whose picture has arrived.
        public var pictures: Int
        public init(id: String, blocks: Int, pictures: Int) {
            (self.id, self.blocks, self.pictures) = (id, blocks, pictures)
        }
    }

    public enum Change: Equatable, Sendable {
        case none
        /// Messages were put above, and nothing else.
        case older
        case other
    }

    public var rows: [Row]
    public var scale: Double

    public init(rows: [Row], scale: Double) {
        (self.rows, self.scale) = (rows, scale)
    }

    public func change(from old: TranscriptStamp) -> Change {
        if self == old { return .none }
        let above = scale == old.scale && !old.rows.isEmpty && rows.count > old.rows.count
            && rows.suffix(old.rows.count).elementsEqual(old.rows)
        return above ? .older : .other
    }
}
