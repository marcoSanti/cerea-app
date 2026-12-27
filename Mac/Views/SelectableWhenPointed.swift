import AppKit
import CereaCore
import QuartzCore
import SwiftUI

private struct SelectsWhenPointedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set on a transcript: its texts are selectable only where the user is about to select.
    var selectsWhenPointed: Bool {
        get { self[SelectsWhenPointedKey.self] }
        set { self[SelectsWhenPointedKey.self] = newValue }
    }
}

extension View {
    /// `.textSelection(.enabled)` for a text of a chat, put directly on the text: in a transcript it
    /// is on while the pointer is over the text or it was the last one pressed (`PointedSelection`).
    /// Turning it rebuilds what this is put on, and nothing around it.
    func selectableWhenPointed() -> some View { modifier(SelectableWhenPointed()) }
}

struct SelectableWhenPointed: ViewModifier {
    #if DEBUG
    /// Every text selectable all the time, as before: for measuring one against the other.
    static var alwaysSelectable = ProcessInfo.processInfo.environment["CEREA_ALWAYS_SELECTABLE"] != nil
    /// For the walk: how often the pointer came to a text or left it, how often one was turned on or
    /// off, and how often a press had it done in time and too late.
    static var hovers = 0
    static var turns = 0
    static var promptTurns = 0
    static var lateTurns = 0
    #endif

    @Environment(\.selectsWhenPointed) private var pointed
    /// VoiceOver reads and selects without a pointer.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var on = false
    @Namespace private var id

    private var always: Bool {
        #if DEBUG
        if Self.alwaysSelectable { return true }
        #endif
        return !pointed || voiceOver
    }

    func body(content: Content) -> some View {
        if always {
            content.textSelection(.enabled)
        } else {
            let _ = SelectionPointer.shared.built(id, on)
            // A stack of one: the pointer is followed by something that stays when the text is rebuilt.
            ZStack {
                if on { content.textSelection(.enabled) } else { content }
            }
            .contentShape(Rectangle())
            .onHover { over in SelectionPointer.shared.hover(id, over) { on = $0 } }
            // A row that comes back may keep its build.
            .onAppear { SelectionPointer.shared.built(id, on) }
            .onDisappear { SelectionPointer.shared.gone(id) }
        }
    }
}

/// Follows the pointer, the buttons and scrolling for all transcripts, and turns texts on and off.
@MainActor
private final class SelectionPointer {
    static let shared = SelectionPointer()

    private var state = PointedSelection<Namespace.ID>()
    /// How to turn each text that matters now: the one under the pointer and the selectable ones.
    private var turn: [Namespace.ID: (Bool) -> Void] = [:]
    private var on: Set<Namespace.ID> = []
    /// The texts whose latest build was the selectable one.
    private var builtOn: Set<Namespace.ID> = []
    /// The window of the text under the pointer.
    private weak var underWindow: NSWindow?
    /// Nothing is turned while a button is down on a text that could not be turned in time.
    private var untilUp = false
    private var watching = false
    private var lastScroll = Date.distantPast
    private var waiting = false
    /// A scroll has ended when nothing of it came for this long, seconds.
    private static let still = 0.15

    func hover(_ id: Namespace.ID, _ over: Bool, set: @escaping (Bool) -> Void) {
        watch()
        #if DEBUG
        SelectableWhenPointed.hovers += 1
        #endif
        if over {
            turn[id] = set
            underWindow = NSApp.window(withWindowNumber: NSWindow.windowNumber(at: NSEvent.mouseLocation,
                                                                             belowWindowWithWindowNumber: 0))
            state.entered(id)
        } else {
            state.left(id)
        }
        apply()
    }

    func built(_ id: Namespace.ID, _ selectable: Bool) {
        if selectable { builtOn.insert(id) } else { builtOn.remove(id) }
    }

    func gone(_ id: Namespace.ID) {
        builtOn.remove(id)
        state.gone(id)
        apply()
    }

    private func apply() {
        guard !untilUp else { return }
        let wanted = state.selectable
        if wanted != on {
            #if DEBUG
            SelectableWhenPointed.turns += wanted.symmetricDifference(on).count
            #endif
            for id in on.subtracting(wanted) { turn[id]?(false) }
            for id in wanted.subtracting(on) { turn[id]?(true) }
            on = wanted
        }
        if turn.count > on.count + 1 { turn = turn.filter { on.contains($0.key) || $0.key == state.under } }
    }

    /// For a press, which is dispatched as soon as the monitor returns: the text under it has to be the
    /// selectable one by then, or the first drag selects nothing and the plain text is replaced under
    /// the button. SwiftUI takes a change of state when its hosting view is next laid out, so that is
    /// asked for now. Where the text has not been built by then, the change is taken back and made once
    /// the button is up: the plain text stays for the press, and its link opens.
    private func applyBeforeDispatch(of event: NSEvent) {
        let before = on
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { apply() }
        // Also a text that the pointer turned on just before, and that has not been built since.
        guard let id = state.under, on.contains(id), !builtOn.contains(id),
              let root = event.window?.contentView else { return }
        var view = root.hitTest(event.locationInWindow)
        while let each = view {
            each.needsLayout = true
            view = each.superview
        }
        root.layoutSubtreeIfNeeded()
        CATransaction.flush()
        guard !builtOn.contains(id) else {
            #if DEBUG
            SelectableWhenPointed.promptTurns += 1
            #endif
            return
        }
        #if DEBUG
        SelectableWhenPointed.lateTurns += 1
        #endif
        let back = before.subtracting([id])
        withTransaction(transaction) {
            for id in on.subtracting(back) { turn[id]?(false) }
            for id in back.subtracting(on) { turn[id]?(true) }
        }
        on = back
        untilUp = true
    }

    private func buttonUp() {
        guard untilUp else { return }
        // After the event has reached the plain text.
        DispatchQueue.main.async { [weak self] in
            self?.untilUp = false
            self?.apply()
        }
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        // For as long as the app runs.
        _ = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown,
                                                        .leftMouseUp, .rightMouseUp, .scrollWheel,
                                                        .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.noticed(event) }
            return event
        }
        // A scroller that is dragged, and momentum.
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            }
        }
    }

    private func noticed(_ event: NSEvent) {
        switch event.type {
        case .leftMouseUp, .rightMouseUp:
            return buttonUp()
        case .mouseMoved:
            // The button's release went elsewhere, as to a menu.
            if untilUp { untilUp = false; apply() }
            guard state.scrolling || state.pointed != state.under else { return }
            state.moved()
        case .leftMouseDown, .rightMouseDown:
            // A scroller moves the view and leaves a selection as it is.
            if event.window?.contentView?.hitTest(event.locationInWindow) is NSScroller { return }
            // A sheet or a popover over the text: what is under the pointer there is not this text.
            if state.under != nil, let underWindow, event.window !== underWindow { return }
            untilUp = false
            state.pressed()
            return applyBeforeDispatch(of: event)
        case .scrollWheel:
            return scrolled()
        case .keyDown:
            // Arrows, pages, ends and space scroll; typed into a field they do nothing here.
            guard [125, 126, 116, 121, 115, 119, 49].contains(event.keyCode),
                  (event.window?.firstResponder as? NSText)?.isEditable != true else { return }
            return scrolled()
        default:
            return
        }
        apply()
    }

    private func scrolled() {
        lastScroll = Date()
        state.scrolled()
        if !waiting { settle(after: Self.still) }
    }

    private func settle(after delay: Double) {
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let left = Self.still + lastScroll.timeIntervalSinceNow
            if left > 0.005 { return settle(after: left) }
            waiting = false
            guard state.scrolling else { return }
            state.settled()
            apply()
        }
    }
}
