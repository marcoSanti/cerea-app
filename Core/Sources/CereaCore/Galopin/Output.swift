import Foundation

/// Splits a byte stream into lines as it arrives. A line is given out without its ending; blank
/// lines are dropped. A line that never ends is cut at `limit`, so it cannot grow without bound.
public struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private let limit: Int

    public init(limit: Int = 64 * 1024) { self.limit = limit }

    public mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []
        for byte in data {
            if byte == 0x0A || byte == 0x0D {
                take(into: &lines)
            } else {
                buffer.append(byte)
                if buffer.count >= limit { take(into: &lines) }
            }
        }
        return lines
    }

    /// What is left when the stream ends without a final newline.
    public mutating func finish() -> [String] {
        var lines: [String] = []
        take(into: &lines)
        return lines
    }

    private mutating func take(into lines: inout [String]) {
        if !buffer.isEmpty { lines.append(String(decoding: buffer, as: UTF8.self)); buffer.removeAll(keepingCapacity: true) }
    }
}
