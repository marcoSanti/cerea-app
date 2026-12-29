import AppKit
import CereaCore
import SwiftUI

/// Sits inside a scroll view's content and keeps it at the end while the user is there.
struct ScrollFollower: NSViewRepresentable {
    var jump: Int
    /// A reply is being written.
    var live: Bool
    /// What is laid out: tells new content to follow from older messages put above.
    var stamp: TranscriptStamp
    /// Raised to keep the view where it is, as when earlier messages are added above.
    var hold: Int
    /// Set while older messages may be asked for: the first one listed.
    var earlier: String? = nil
    /// Older messages are laid out ahead of need. Not where a page of them is laid out all at once, as
    /// in a session.
    var ahead = true
    var onNearTop: () -> Void = {}
    var scroller: TranscriptScroller? = nil
    var rail: RailTracker? = nil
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
        view.earlier = earlier
        view.ahead = ahead
        view.onNearTop = onNearTop
        view.rail = rail
        scroller?.view = view
        return view
    }

    func updateNSView(_ view: FollowerView, context: Context) {
        view.onResized = onResized
        view.onJumpOffer = onJumpOffer
        view.onNearTop = onNearTop
        view.rail = rail
        view.ahead = ahead
        scroller?.view = view
        if view.earlier != earlier {
            view.earlier = earlier
            view.askedEarlier = false
            view.stepSoon()
        }
        if view.holds != hold {
            view.holds = hold
            view.hold()
        } else {
            switch stamp.change(from: view.stamp) {
            case .none: break
            case .older: view.prepending()
            case .other:
                view.releasePlace()
                view.expectGrowth()
            }
            if view.live != live {
                if live { view.releasePlace() }
                view.expectGrowth()
            }
        }
        // A reply that ended: what waited for it can go on.
        if view.live && !live { view.checkTop(after: 0.5) }
        view.live = live
        view.stamp = stamp
        if view.jumps != jump {
            view.jumps = jump
            rail?.userMoved()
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
        var stamp = TranscriptStamp(rows: [], scale: 1)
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
        /// On the way to a message, from when it was asked for until the scrolls to it are done.
        private var going = false
        private var revealed: Set<String> = []
        var earlier: String?
        var ahead = true
        var onNearTop: () -> Void = {}
        weak var rail: RailTracker?
        var askedEarlier = false
        /// A chat that was just opened has not gone to its end yet: its top is not where the user is.
        private var settled = Date.distantFuture
        /// Until then only what is about to be seen is laid out: opening a chat comes first.
        private var opened = Date.distantFuture
        /// Set while older messages are put above, and a moment after their height arrived.
        private var place: PlaceFromEnd?
        private var placeNumber = 0
        /// The next step is not before this.
        private var nextStep = Date.distantPast
        /// The look at the top after a wheel or a key, which say nothing of their end.
        private var look: DispatchWorkItem?

        /// The user's hand is on the view.
        var userMoves: Bool { liveScrolling || Date() < userUntil }
        var following: Bool { stick.following }
        var offset: Double? { measure()?.offset }

        func checkTop(after delay: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.checkTop() }
        }

        /// The step just asked for is in: the next one after the run loop has had its turn.
        func stepSoon() {
            let pause = EarlierMessages.pause(moving: userMoves)
            // A longer wait that is running, as after a click, stays.
            nextStep = max(nextStep, Date().addingTimeInterval(pause))
            checkTop(after: nextStep.timeIntervalSinceNow + 0.005)
        }

        private func checkTopAfterHand() {
            look?.cancel()
            let next = DispatchWorkItem { [weak self] in self?.checkTop() }
            look = next
            // A little after `userMoves` ends.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: next)
        }

        private func checkTop() {
            guard !askedEarlier, earlier != nil, Date() >= settled, Date() >= nextStep, window != nil,
                  let now = measure(),
                  EarlierMessages.wanted(offset: now.offset, viewport: now.viewport, more: true,
                                         loading: false, failed: false, moving: userMoves,
                                         waits: live || !ahead || Date() < opened) else { return }
            // While a reply grows below, nothing keeps the place under the user's hand at the end.
            if live && following && userMoves { return checkTop(after: 0.45) }
            askedEarlier = true
            let load = onNearTop
            DispatchQueue.main.async { load() }
        }

        /// Older messages are about to be put above: what is on screen stays there (`PlaceFromEnd`).
        func keepPlace() {
            guard let now = measure() else { return }
            place = PlaceFromEnd(content: now.content, offset: now.offset, viewport: now.viewport)
            placeNumber += 1
            // In case their height never comes. A turn that lays them out holds this back as long as it takes.
            releasePlace(after: 0.5)
        }

        /// Older messages are being put above without `keepPlace`: a view at the end stays there, and
        /// their height is not taken for something new to follow.
        func prepending() {
            if place == nil && stick.following && !live { keepPlace() }
        }

        /// A button or a key went down, or the button came up and its action follows.
        private func userActed() {
            nextStep = max(nextStep, Date().addingTimeInterval(EarlierMessages.afterAct))
            checkTopAfterHand()
            if var held = place { place = held.userActed() ? nil : held }
        }

        func releasePlace() { place = nil }
        var keepsPlace: Bool { place != nil }

        private func releasePlace(after delay: Double) {
            let number = placeNumber
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if let self, placeNumber == number { releasePlace() }
            }
        }

        private func holdPlace(_ now: (offset: Double, content: Double, viewport: Double)) {
            guard var held = place else { return }
            let before = held.content
            let target = held.observe(content: now.content, offset: now.offset)
            place = held
            guard let target else { return }
            // It may be measured once more, unless the user has clicked or typed since; after that,
            // what changes height is something else.
            if held.done { place = nil } else if held.content != before { releasePlace(after: 0.15) }
            scroll(to: target)
        }

        /// Puts the view at `target`, leaving following as it is.
        func keep(at target: Double) {
            scroll(to: target)
            offer()
        }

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

        /// The view goes to a message: the scrolls to it come next, and then `arrived`.
        func hold() {
            place = nil
            growsUntil = .distantPast
            stick.hold()
            going = true
            // In case the scrolls never come. Asked twice: after a long layout the first may come together
            // with the scrolls, before they have moved anything.
            let number = holds
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.arrived(number) }
            }
        }

        /// The last scroll of the way that `number` (`holds`) began has been asked for, and has had a
        /// moment to happen. Said by who scrolls, not timed from the start: a long layout holds the
        /// scrolls back.
        func arrived(_ number: Int) {
            guard going, holds == number, let now = measure() else { return }
            going = false
            stick.arrived(offset: now.offset, content: now.content, viewport: now.viewport, written: live)
            if stick.following { expectGrowth() }
            moved()
        }

        private func watch() {
            guard window != nil, observers.isEmpty, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            // A long chat is still being laid out when it opens.
            expectGrowth(2)
            settled = Date().addingTimeInterval(0.6)
            opened = Date().addingTimeInterval(1.5)
            checkTop(after: 0.65)
            // Ahead of need, once the chat is there.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.checkTop() }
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
            on(NSScrollView.willStartLiveScrollNotification, scroll) { view, _ in
                view.liveScrolling = true
                view.going = false
            }
            on(NSScrollView.didEndLiveScrollNotification, scroll) { view, _ in
                view.moved()
                view.liveScrolling = false
                view.checkTop(after: 0.2)
            }
            on(.askAppeared, nil) { view, note in
                if let ask = note.object as? AskAnchorView { view.reveal(ask) }
            }
            // Wheel, keys and dragging, which say nothing of their own.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseUp,
                                                                 .rightMouseDown, .otherMouseDown, .leftMouseDragged]) { [weak self] event in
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
            case .leftMouseUp, .rightMouseDown, .otherMouseDown:
                if inside() { userActed() }
                return
            case .keyDown:
                userActed()
                // Arrows, pages, ends and space; not the ones typed into a field.
                guard [125, 126, 116, 121, 115, 119, 49].contains(event.keyCode),
                      (window?.firstResponder as? NSText)?.isEditable != true else { return }
            case .leftMouseDown:
                guard inside() else { return }
                userActed()
                guard window?.contentView?.hitTest(event.locationInWindow) is NSScroller else { return }
            default:
                guard inside() else { return }
            }
            userUntil = Date().addingTimeInterval(0.4)
            going = false
            checkTopAfterHand()
            rail?.userMoved()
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
            guard !moving, var now = measure() else { return }
            if place != nil {
                holdPlace(now)
                now = measure() ?? now
            }
            if let new = enclosingScrollView?.contentView.bounds.size, new != size {
                if size != .zero {
                    place = nil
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
                                          byUser: byUser, grows: live || Date() < growsUntil,
                                          going: going) {
                scroll(to: target)
                if !again { DispatchQueue.main.async { [weak self] in self?.moved(again: true) } }
            }
            offer()
            checkTop()
            if let rail, let scrollView = enclosingScrollView {
                rail.moved(in: scrollView.documentView, visible: scrollView.documentVisibleRect, following: stick.following)
            }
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
            place = nil
            scroll(to: target)
            offer()
        }

        func jumpToEnd() {
            place = nil
            going = false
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

/// Lets the transcript put the view somewhere, when content was added above.
@MainActor
final class TranscriptScroller {
    weak var view: ScrollFollower.FollowerView?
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
