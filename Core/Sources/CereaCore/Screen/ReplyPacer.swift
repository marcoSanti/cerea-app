import Foundation

/// How much of a reply that is being written is shown, so that it appears word by word at the pace
/// its text arrives rather than in the jumps of the network. The rules are those of Cerea's
/// smoothStreamUpdates (messageUpdates.ts).
public struct ReplyPacer: Sendable {
    /// Seconds between two words, at most and at least.
    static let maxSpacing = 0.08, minSpacing = 0.005
    /// Bytes per second a slow reply is never written under.
    static let minRate = 300.0
    /// Nothing waits longer than this after it arrived.
    static let maxHeld = 0.4
    /// The arrival rate is that of about the last second.
    static let rateSpan = 1.0
    /// Text without spaces is written this many bytes at a time.
    static let maxPiece = 64

    /// Bytes of UTF-8 shown.
    public private(set) var shown: Int
    private var total: Int
    /// What arrived and is not all shown: up to where, and when.
    private var arrivals: [(end: Int, at: Double)] = []
    private var arrived = 0.0
    private var arrivedAt: Double?
    private var next = 0.0

    /// What is there at the start is shown at once: a chat opened again writes nothing anew.
    public init(shown text: String) {
        shown = text.utf8.count
        total = shown
    }

    public var done: Bool { shown >= total }

    /// The text as it now is.
    public mutating func take(_ text: String, at now: Double) {
        let count = text.utf8.count
        if count < total {
            // Replaced by something shorter: shown as it is.
            shown = min(shown, count)
            arrivals = []
        } else if count > total {
            if let last = arrivedAt { arrived *= exp((last - now) / Self.rateSpan) }
            arrived += Double(count - total)
            arrivedAt = now
            arrivals.append((count, now))
        }
        total = count
    }

    /// Writes the words that are due and returns what is shown.
    public mutating func step(_ text: String, at now: Double) -> String {
        let bytes = text.utf8
        total = bytes.count
        shown = min(shown, total)
        // Time the screen did not ask is not made up for all at once.
        next = max(next, now - Self.maxSpacing)
        while shown < total {
            arrivals.removeAll { $0.end <= shown }
            let deadline = (arrivals.first?.at ?? now) + Self.maxHeld
            guard next <= now || deadline <= now else { break }
            let end = Self.piece(bytes, from: shown)
            let length = end - shown
            shown = end
            let rate = arrivedAt.map { arrived * exp(($0 - now) / Self.rateSpan) / Self.rateSpan } ?? 0
            let backlog = Double(total - shown) / max(0.001, deadline - now)
            let target = max(rate * 1.1, Self.minRate, backlog)
            let spacing = max(backlog > Self.minRate ? 0 : Self.minSpacing, min(Self.maxSpacing, Double(length) / target))
            next = max(next, now - Self.maxSpacing) + spacing
        }
        return String(decoding: bytes.prefix(shown), as: UTF8.self)
    }

    /// The end of the next word and the space after it, or of a piece of text with none.
    private static func piece(_ bytes: String.UTF8View, from start: Int) -> Int {
        var index = bytes.index(bytes.startIndex, offsetBy: start)
        var at = start
        var word = false
        while index != bytes.endIndex {
            let byte = bytes[index]
            let space = byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
            if space { if word { return at + 1 } } else { word = true }
            // Not between the bytes of one character.
            if at - start >= maxPiece, byte & 0xC0 != 0x80 { return at }
            index = bytes.index(after: index)
            at += 1
        }
        return at
    }
}
