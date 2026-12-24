import Foundation

/// Places for the reply streams of one client. The server gives a sign-in 8 streams at once: 7 are
/// for replies, so the feed always has one. Who was asked for last goes first.
final class StreamPlaces: @unchecked Sendable {
    static let limit = 7

    private let lock = NSLock()
    private var free = StreamPlaces.limit
    private var asked = 0
    private var waiting: [(ticket: Int, wake: CheckedContinuation<Void, Error>)] = []
    /// Cancelled before they were in the queue.
    private var cancelled: Set<Int> = []

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// A follower's turn: the later, the higher.
    func ticket() -> Int { locked { asked += 1; return asked } }

    /// A place at once, or false.
    func tryTake() -> Bool {
        locked {
            guard free > 0 else { return false }
            free -= 1
            return true
        }
    }

    /// Waits for a place; throws when cancelled, holding none.
    func take(_ ticket: Int) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled.remove(ticket) != nil {
                    lock.unlock()
                    return wake.resume(throwing: CancellationError())
                }
                if free > 0 {
                    free -= 1
                    lock.unlock()
                    return wake.resume()
                }
                waiting.append((ticket, wake))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            guard let i = waiting.firstIndex(where: { $0.ticket == ticket }) else {
                cancelled.insert(ticket)
                return lock.unlock()
            }
            let gone = waiting.remove(at: i)
            lock.unlock()
            gone.wake.resume(throwing: CancellationError())
        }
        // Granted and cancelled at once: the place goes back.
        if locked({ cancelled.remove(ticket) != nil }) || Task.isCancelled {
            give()
            throw CancellationError()
        }
    }

    func give() {
        let next: CheckedContinuation<Void, Error>? = locked {
            guard let i = waiting.indices.max(by: { waiting[$0].ticket < waiting[$1].ticket }) else {
                free += 1
                return nil
            }
            return waiting.remove(at: i).wake
        }
        next?.resume()
    }

    /// For a holder about to connect again: false when it gave its place to one asked for later.
    func keep(_ ticket: Int) -> Bool {
        let next: CheckedContinuation<Void, Error>? = locked {
            guard let i = waiting.indices.max(by: { waiting[$0].ticket < waiting[$1].ticket }),
                  waiting[i].ticket > ticket else { return nil }
            return waiting.remove(at: i).wake
        }
        next?.resume()
        return next == nil
    }
}
