import Foundation

/// How much of a long chat is laid out: the newest messages that fill a view, and older ones as the
/// user scrolls up to them. A message weighs about the characters it shows.
public enum TranscriptWindow {
    /// What fills a view when a chat opens, and what one step upwards adds: about one message. Laying
    /// out is the slow part, so a step is small and the next follows on its own (`EarlierMessages`).
    public static let opening = 3_500, step = 600
    /// Where the view can't be kept in the turn that lays a step out (`EarlierMessages.keepsFromEnd`):
    /// fewer and larger steps.
    public static let largeStep = 4_000

    /// Where the messages to list begin when those from `end` on are listed: at least `least` more,
    /// and back until they weigh `weight`.
    public static func start(before end: Int, least: Int = 2, weight: Int, of: (Int) -> Int) -> Int {
        var start = end, sum = 0
        while start > 0, end - start < least || sum < weight {
            start -= 1
            sum += of(start)
        }
        return start
    }

    /// Where to begin when the first listed message, `first`, has left the branch, as when its
    /// version is switched: at the first message that was not on the `previous` path, so that the
    /// chosen one is listed. `count` were listed.
    public static func start(at first: String, count: Int, previous: [String], now: [String]) -> Int {
        if let same = now.firstIndex(of: first) { return same }
        let known = Set(previous)
        return now.indices.first { !known.contains(now[$0]) && ($0 == 0 || known.contains(now[$0 - 1])) }
            ?? max(0, now.count - count)
    }
}
