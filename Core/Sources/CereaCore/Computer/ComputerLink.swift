#if os(macOS) || os(Linux)
import Foundation

/// Whether galopin has its connection to the server, from the lines it writes.
final class ComputerLink: @unchecked Sendable {
    private let lock = NSLock()
    private var up = false
    private var skipped = false

    var isUp: Bool { lock.lock(); defer { lock.unlock() }; return up }

    /// The start under way, or the last one, could not fetch the server's models, so galopin left
    /// the engine's config as it was. It does that before it connects.
    var refreshSkipped: Bool { lock.lock(); defer { lock.unlock() }; return skipped }

    /// Nothing is known of a connection that was ended.
    func reset() {
        lock.lock(); up = false; skipped = false; lock.unlock()
    }

    func received(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        if line.contains("link: connected (") {
            up = true
        } else if line == GalopinSupervisor.startLine {
            // Other commands write a line of their own while this one runs on.
            up = false
            skipped = false
        } else if line.contains("link: disconnected") {
            up = false
        } else if line.contains("model refresh skipped") {
            skipped = true
        }
    }
}
#endif
