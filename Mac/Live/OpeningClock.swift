#if DEBUG
import AppKit
import CereaCore
import QuartzCore

/// The clock of the `--opening` run: from a click on a chat to its page arriving, being decoded,
/// becoming the screen's state, being put into the store, laid out and drawn, and to the main thread
/// being idle; and how often the store and the views were redone on the way. Times are milliseconds
/// from the click, and only the first of each mark counts.
final class OpeningClock: @unchecked Sendable {
    static let shared = OpeningClock()

    enum Count: Int, CaseIterable { case apply, store, transcriptBody, messageBody }

    private static let marks = ["answer", "decoded", "built", "stored", "layout", "drawn"]
    /// A stretch of the main run loop this long without sleeping is work.
    private static let busy = 0.02

    private let lock = NSLock()
    private var chat: String?
    private var start = 0.0
    private var times: [String: Int] = [:]
    private var counts = [Int](repeating: 0, count: Count.allCases.count)
    private var firstPage = 0
    private weak var window: NSWindow?
    /// When the run loop last woke, and when the last stretch of work ended.
    private var woke = 0.0
    private var worked = 0.0
    private var observer: CFRunLoopObserver?

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Once, on the main thread, before anything is read.
    func watch() {
        OpeningHooks.mark = { OpeningClock.shared.mark($0) }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        // Last of the observers: after what SwiftUI and Core Animation do before the loop sleeps.
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [self] _, activity in
            locked {
                if activity == .afterWaiting { woke = now }
                else if now - woke > Self.busy { worked = now }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func begin(chat: String, window: NSWindow?) {
        locked {
            self.chat = chat
            self.window = window
            times = [:]
            counts = counts.map { _ in 0 }
            firstPage = 0
            start = now
            woke = start
            worked = start
        }
    }

    var elapsed: Int { locked { Int((now - start) * 1000) } }
    /// When the main thread last finished a stretch of work.
    var lastBusy: Int { locked { Int((worked - start) * 1000) } }
    func time(_ mark: String) -> Int? { locked { times[mark] } }

    func mark(_ name: String) {
        locked {
            if chat != nil, times[name] == nil { times[name] = Int((now - start) * 1000) }
        }
    }

    func count(_ what: Count) {
        locked { if chat != nil { counts[what.rawValue] += 1 } }
    }

    private func isOpened(_ transcript: TranscriptState) -> Bool {
        locked { chat != nil && transcript.chat == chat } && !transcript.messages.isEmpty
    }

    func built(_ transcript: TranscriptState) {
        if isOpened(transcript) { mark("built") }
    }

    /// The store has a new transcript.
    @MainActor func stored(_ transcript: TranscriptState) {
        count(.store)
        guard isOpened(transcript), time("stored") == nil else { return }
        mark("stored")
        locked { firstPage = transcript.messages.count }
        let before = locked { counts[Count.messageBody.rawValue] }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.layOut(after: before, tries: 0) } }
    }

    /// Lays the window out until SwiftUI has built a message since the store had them, then draws it.
    @MainActor private func layOut(after built: Int, tries: Int) {
        let window = locked { self.window }
        window?.contentView?.layoutSubtreeIfNeeded()
        if locked({ counts[Count.messageBody.rawValue] }) == built, tries < 1000 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) {
                MainActor.assumeIsolated { self.layOut(after: built, tries: tries + 1) }
            }
            return
        }
        mark("layout")
        window?.displayIfNeeded()
        CATransaction.flush()
        mark("drawn")
    }

    /// Stops counting and says what was measured; "-" for what did not happen.
    func end() -> String {
        locked {
            chat = nil
            let idle = times["drawn"].map { "\(max($0, Int((worked - start) * 1000)))" } ?? "-"
            let marked = Self.marks.map { name in "\(name) \(times[name].map { "\($0)" } ?? "-")" }.joined(separator: ", ")
            return "\(marked), idle \(idle) ms; applies \(counts[Count.apply.rawValue]), "
                + "store updates \(counts[Count.store.rawValue]), "
                + "transcript bodies \(counts[Count.transcriptBody.rawValue]), "
                + "message bodies \(counts[Count.messageBody.rawValue]); \(firstPage) first"
        }
    }
}
#endif
