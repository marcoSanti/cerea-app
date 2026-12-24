import AppKit
import CereaCore
import SwiftUI

/// Sits inside a scroll view's content and keeps it at the end while the user is there.
struct ScrollFollower: NSViewRepresentable {
    var jump: Int
    /// A reply is being written.
    var live: Bool
    /// Changes when there is something new to follow: messages, blocks, pictures, text size.
    var stamp: String
    /// Raised to keep the view where it is, as when earlier messages are added above.
    var hold: Int
    /// The window has a new size and the view is following: the list is asked to show its end.
    var onResized: () -> Void
    var onJumpOffer: (Bool) -> Void

    func makeNSView(context: Context) -> FollowerView {
        let view = FollowerView()
        view.jumps = jump
        view.stamp = stamp
        view.holds = hold
        view.live = live
        view.onResized = onResized
        view.onJumpOffer = onJumpOffer
        return view
    }

    func updateNSView(_ view: FollowerView, context: Context) {
        view.onResized = onResized
        view.onJumpOffer = onJumpOffer
        if view.holds != hold {
            view.holds = hold
            view.hold()
        } else if view.stamp != stamp || view.live != live {
            view.expectGrowth()
        }
        view.live = live
        view.stamp = stamp
        if view.jumps != jump {
            view.jumps = jump
            view.expectGrowth()
            DispatchQueue.main.async { view.jumpToEnd() }
        }
    }

    final class FollowerView: NSView {
        var onResized: () -> Void = {}
        var onJumpOffer: (Bool) -> Void = { _ in }
        var jumps = 0
        var holds = 0
        var live = false
        var stamp = ""
        private var stick = StickToBottom()
        private var offered = false
        private var observers: [NSObjectProtocol] = []
        private var monitor: Any?
        private var moving = false
        private var liveScrolling = false
        /// The last sign of a user's hand, and until when longer content is new content.
        private var userUntil = Date.distantPast
        private var growsUntil = Date.distantPast
        private var size = CGSize.zero
        private var revealed: Set<String> = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.watch() } }
        }

        deinit { stop() }

        private func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Layout takes a moment: what grows in it is followed.
        func expectGrowth(_ seconds: Double = 1) { growsUntil = max(growsUntil, Date().addingTimeInterval(seconds)) }

        func hold() {
            growsUntil = .distantPast
            stick.hold()
        }

        private func watch() {
            guard window != nil, observers.isEmpty, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            // A long chat is still being laid out when it opens.
            expectGrowth(2)
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            document.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            func on(_ name: Notification.Name, _ object: Any?, _ act: @escaping @MainActor (FollowerView, Notification) -> Void) {
                observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated { if let self { act(self, note) } }
                })
            }
            on(NSView.boundsDidChangeNotification, clip) { view, _ in view.moved() }
            on(NSView.frameDidChangeNotification, clip) { view, _ in view.moved() }
            on(NSView.frameDidChangeNotification, document) { view, _ in view.moved() }
            // Trackpad and scroller.
            on(NSScrollView.willStartLiveScrollNotification, scroll) { view, _ in view.liveScrolling = true }
            on(NSScrollView.didEndLiveScrollNotification, scroll) { view, _ in view.moved(); view.liveScrolling = false }
            on(.askAppeared, nil) { view, note in
                if let ask = note.object as? AskAnchorView { view.reveal(ask) }
            }
            // Wheel, keys and dragging, which say nothing of their own.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged]) { [weak self] event in
                self?.noticed(event)
                return event
            }
            moved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.moved() }
        }

        private func noticed(_ event: NSEvent) {
            guard let scroll = enclosingScrollView, event.window === window else { return }
            let inside = { scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) }
            switch event.type {
            case .keyDown:
                // Arrows, pages, ends and space; not the ones typed into a field.
                guard [125, 126, 116, 121, 115, 119, 49].contains(event.keyCode),
                      (window?.firstResponder as? NSText)?.isEditable != true else { return }
            case .leftMouseDown:
                guard inside(), window?.contentView?.hitTest(event.locationInWindow) is NSScroller else { return }
            default:
                guard inside() else { return }
            }
            userUntil = Date().addingTimeInterval(0.4)
        }

        /// How far down, and how tall, counting the insets the toolbar adds.
        private func measure() -> (offset: Double, content: Double, viewport: Double)? {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return nil }
            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let height = document.frame.height
            let top = document.isFlipped ? clip.bounds.minY : height - clip.bounds.maxY
            return (Double(top + insets.top), Double(height + insets.top + insets.bottom), Double(clip.bounds.height))
        }

        private func scroll(to offset: Double) {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let top = CGFloat(offset) - insets.top
            let y = document.isFlipped ? top : document.frame.height - clip.bounds.height - top
            moving = true
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
            moving = false
            if let now = measure() { stick.moved(to: now.offset) }
        }

        /// `again` is the second look after a scroll: what changed during it sent no word.
        private func moved(again: Bool = false) {
            guard !moving, let now = measure() else { return }
            if let new = enclosingScrollView?.contentView.bounds.size, new != size {
                if size != .zero {
                    expectGrowth(0.6)
                    // The layout can move things about long after a new window size.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        // An offset alone can land among rows that are not laid out: a blank view.
                        if let self, stick.following { expectGrowth(0.6); onResized() }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.moved() }
                }
                size = new
            }
            // VoiceOver scrolls without events.
            let byUser = liveScrolling || Date() < userUntil
                || (NSWorkspace.shared.isVoiceOverEnabled && !live && Date() >= growsUntil)
            if let target = stick.observe(offset: now.offset, content: now.content, viewport: now.viewport,
                                          byUser: byUser, grows: live || Date() < growsUntil) {
                scroll(to: target)
                if !again { DispatchQueue.main.async { [weak self] in self?.moved(again: true) } }
            }
            offer()
        }

        /// Something that waits for the user and is taller than the view shows its top, once.
        private func reveal(_ ask: AskAnchorView) {
            guard ask.enclosingScrollView === enclosingScrollView, let document = enclosingScrollView?.documentView,
                  !revealed.contains(ask.id), let now = measure() else { return }
            revealed.insert(ask.id)
            let frame = ask.convert(ask.bounds, to: document)
            guard document.isFlipped, let target = stick.reveal(top: Double(frame.minY), height: Double(frame.height),
                                                                content: now.content, viewport: now.viewport) else { return }
            growsUntil = .distantPast
            scroll(to: target)
            offer()
        }

        func jumpToEnd() {
            guard let now = measure() else { return }
            _ = stick.observe(offset: now.offset, content: now.content, viewport: now.viewport)
            _ = stick.jump()
            scroll(to: max(0, now.content - now.viewport))
            offer()
        }

        private func offer() {
            guard stick.showsJump != offered else { return }
            offered = stick.showsJump
            let value = offered
            DispatchQueue.main.async { [weak self] in self?.onJumpOffer(value) }
        }
    }
}

extension Notification.Name {
    static let askAppeared = Notification.Name("cerea.askAppeared")
}

/// Lies behind an open ask and tells the transcript where it is.
struct AskAnchor: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> AskAnchorView { AskAnchorView(id: id) }
    func updateNSView(_ view: AskAnchorView, context: Context) {}
}

final class AskAnchorView: NSView {
    let id: String
    init(id: String) { self.id = id; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // After the chat has gone to its end.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if let self, window != nil { NotificationCenter.default.post(name: .askAppeared, object: self) }
        }
    }
}
