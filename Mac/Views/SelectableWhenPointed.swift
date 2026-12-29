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

/// The part of a transcript that a text is in, and if its texts are selectable now.
struct SelectablePart: Equatable {
    let id: Namespace.ID
    let on: Bool
}

private struct SelectablePartKey: EnvironmentKey { static let defaultValue: SelectablePart? = nil }
private struct InSelectablePartKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var selectablePart: SelectablePart? {
        get { self[SelectablePartKey.self] }
        set { self[SelectablePartKey.self] = newValue }
    }
    /// Apart from the one above, which changes as the pointer comes and goes.
    var inSelectablePart: Bool {
        get { self[InSelectablePartKey.self] }
        set { self[InSelectablePartKey.self] = newValue }
    }
}

extension View {
    /// `.textSelection(.enabled)` for a text of a chat, put directly on the text: within a
    /// `selectablePart()` it is on while that part is pointed at or was the last one pressed. Turning
    /// it rebuilds what this is put on, and nothing around it.
    func selectableWhenPointed() -> some View { modifier(SelectableWhenPointed()) }

    /// In a transcript, a part whose texts become selectable together (`PointedSelection`): small enough
    /// that turning them is not felt. Needs `followsPointerForItsParts()` around it.
    /// One inside another is none. `enabled` is false where the content has parts of its own.
    func selectablePart(enabled: Bool = true) -> some View { modifier(FollowsPointer(enabled: enabled)) }
}

struct SelectableWhenPointed: ViewModifier {
    #if DEBUG
    /// Every text selectable all the time, as before: for measuring one against the other.
    static var alwaysSelectable = ProcessInfo.processInfo.environment["CEREA_ALWAYS_SELECTABLE"] != nil
    /// For the walk: how often the pointer came to a part or left it, how often one was turned on or
    /// off, and how often a press had it done in time and too late.
    static var hovers = 0
    static var turns = 0
    static var promptTurns = 0
    static var lateTurns = 0
    #endif

    @Environment(\.selectablePart) private var part

    func body(content: Content) -> some View {
        let _ = part.map { SelectionPointer.shared.built($0) }
        Group {
            if part?.on ?? true { content.textSelection(.enabled) } else { content }
        }
        // A row that comes back may keep its build.
        .onAppear { if let part { SelectionPointer.shared.built(part) } }
    }
}

/// The parts of one message, and where they are in it. Each scroll asks every view that follows the
/// pointer if it came over it, so only the message follows it; its parts say where they are once the
/// pointer rests there.
@MainActor @Observable
final class MessageParts {
    fileprivate var measured = false
    @ObservationIgnored fileprivate var frames: [Namespace.ID: CGRect] = [:]
    @ObservationIgnored fileprivate var turn: [Namespace.ID: (Bool) -> Void] = [:]
    /// Where the pointer is in it.
    @ObservationIgnored fileprivate var pointer: CGPoint?

    fileprivate var pointed: Namespace.ID? {
        pointer.flatMap { at in frames.first { $0.value.contains(at) }?.key }
    }
}

private struct MessagePartsKey: EnvironmentKey { static let defaultValue: MessageParts? = nil }

extension EnvironmentValues {
    fileprivate var messageParts: MessageParts? {
        get { self[MessagePartsKey.self] }
        set { self[MessagePartsKey.self] = newValue }
    }
}

extension View {
    /// On each message of a transcript that `selectsWhenPointed`, around its parts.
    func followsPointerForItsParts() -> some View { modifier(MessageFollowsPointer()) }
}

private let messageSpace = "message"

private struct MessageFollowsPointer: ViewModifier {
    @State private var parts = MessageParts()

    func body(content: Content) -> some View {
        content
            .environment(\.messageParts, parts)
            .coordinateSpace(.named(messageSpace))
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let at): SelectionPointer.shared.over(parts, at: at)
                case .ended: SelectionPointer.shared.left(parts)
                }
            }
            .onDisappear { SelectionPointer.shared.removed(parts) }
    }
}

private struct FollowsPointer: ViewModifier {
    let enabled: Bool
    @Environment(\.selectsWhenPointed) private var pointed
    @Environment(\.inSelectablePart) private var within
    @Environment(\.messageParts) private var message
    /// VoiceOver reads and selects without a pointer.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var on = false
    @Namespace private var id

    private var follows: Bool {
        #if DEBUG
        if SelectableWhenPointed.alwaysSelectable { return false }
        #endif
        return pointed && !within && message != nil
    }

    func body(content: Content) -> some View {
        if follows, let message {
            // Turned on or off, nothing here changes what the content is.
            content
                .environment(\.selectablePart, enabled ? SelectablePart(id: id, on: on || voiceOver) : nil)
                .environment(\.inSelectablePart, enabled)
                .background {
                    if enabled && message.measured {
                        Color.clear
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(messageSpace)) } action: {
                                SelectionPointer.shared.placed(id, at: $0, in: message) { on = $0 }
                            }
                            .onDisappear { message.frames[id] = nil; message.turn[id] = nil }
                    }
                }
                .onChange(of: enabled) { if !enabled { SelectionPointer.shared.gone(id) } }
                .onDisappear { SelectionPointer.shared.gone(id) }
        } else {
            content
        }
    }
}

/// Follows the pointer, the buttons and scrolling for all transcripts, and turns parts on and off.
@MainActor
private final class SelectionPointer {
    static let shared = SelectionPointer()

    private var state = PointedSelection<Namespace.ID>()
    /// How to turn each part that matters now: the one under the pointer and the selectable ones.
    private var turn: [Namespace.ID: (Bool) -> Void] = [:]
    private var on: Set<Namespace.ID> = []
    /// The parts that have text, and those whose texts were last built selectable.
    private var withText: Set<Namespace.ID> = []
    private var builtOn: Set<Namespace.ID> = []
    /// The message under the pointer, and the one whose parts say where they are.
    private weak var message: MessageParts?
    private weak var measured: MessageParts?
    private var settling: DispatchWorkItem?
    /// The window of the part under the pointer.
    private weak var underWindow: NSWindow?
    /// Nothing is turned while a button is down on a text that could not be turned in time.
    private var untilUp = false
    private var watching = false
    private var lastScroll = Date.distantPast
    private var resting: DispatchWorkItem?
    /// A pointer that only passes turns nothing, seconds.
    private static let rest = 0.06
    /// The hand that scrolls may move the pointer a little, seconds.
    private static let still = 0.15

    /// The pointer is over a message: it moved there, or the message moved under it.
    func over(_ parts: MessageParts, at point: CGPoint) {
        watch()
        parts.pointer = point
        if message !== parts {
            message?.pointer = nil
            message = parts
            seeWindow()
        }
        // While it scrolls, nothing but where the pointer is: `settled` does the rest.
        guard !state.scrolling else { return }
        seeWindow()
        measure()
        find()
    }

    func left(_ parts: MessageParts) {
        parts.pointer = nil
        guard message === parts else { return }
        message = nil
        find()
    }

    /// Its row is no longer laid out: should it come back, its parts say anew where they are.
    func removed(_ parts: MessageParts) {
        if measured === parts { measured = nil }
        parts.measured = false
        left(parts)
    }

    private func seeWindow() {
        underWindow = NSApp.window(withWindowNumber: NSWindow.windowNumber(at: NSEvent.mouseLocation,
                                                                         belowWindowWithWindowNumber: 0))
    }

    /// Where a part is in its message, once that is measured and each time it changes.
    func placed(_ id: Namespace.ID, at frame: CGRect, in parts: MessageParts, set: @escaping (Bool) -> Void) {
        parts.frames[id] = frame
        parts.turn[id] = set
        if message === parts { find() }
    }

    /// The message under the pointer says where its parts are, and the one before it no longer does.
    private func measure() {
        guard let message, measured !== message else { return }
        measured?.measured = false
        message.measured = true
        measured = message
    }

    /// Which part the pointer is over now.
    private func find() {
        let id = message?.pointed
        guard id != state.under else { return }
        #if DEBUG
        SelectableWhenPointed.hovers += 1
        #endif
        if let id {
            turn[id] = message?.turn[id]
            state.entered(id)
        } else if let under = state.under {
            state.left(under)
        }
        applyAtRest()
    }

    /// A scroll is over: the part that came under the pointer is known by the next press.
    private func settled() {
        measure()
        find()
    }

    /// Said by each text as it is built.
    func built(_ part: SelectablePart) {
        withText.insert(part.id)
        if part.on { builtOn.insert(part.id) } else { builtOn.remove(part.id) }
    }

    func gone(_ id: Namespace.ID) {
        withText.remove(id)
        builtOn.remove(id)
        state.gone(id)
        // Else the next move or press does it.
        if !state.scrolling { apply() }
    }

    private func applyAtRest() {
        guard state.selectable != on else { return }
        resting?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // A scroll that began meanwhile: the next move asks again.
            guard let self, !state.scrolling else { return }
            apply()
        }
        resting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rest, execute: work)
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
        // Also a part that the pointer turned on just before, and that has not been built since.
        guard let id = state.under, withText.contains(id), on.contains(id), !builtOn.contains(id),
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
            guard state.scrolling || state.pointed != state.under, -lastScroll.timeIntervalSinceNow > Self.still else { return }
            measure()
            find()
            state.moved()
            return applyAtRest()
        case .leftMouseDown, .rightMouseDown:
            // A scroller moves the view and leaves a selection as it is.
            if event.window?.contentView?.hitTest(event.locationInWindow) is NSScroller { return }
            // A sheet or a popover over the text: what is under the pointer there is not this text.
            if state.under != nil, let underWindow, event.window !== underWindow { return }
            // A press so soon after a scroll that the parts under it are not known yet: it goes to the
            // plain text, which nothing may replace under the button.
            untilUp = message.map { measured !== $0 || $0.frames.isEmpty } ?? false
            measure()
            find()
            state.pressed()
            return untilUp ? () : applyBeforeDispatch(of: event)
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
    }

    private func scrolled() {
        lastScroll = Date()
        state.scrolled()
        settle(after: Self.still)
    }

    /// One wait at a time: a scroll says so many times a second.
    private func settle(after wait: TimeInterval) {
        guard settling == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            settling = nil
            let left = Self.still + lastScroll.timeIntervalSinceNow
            if left > 0.001 { settle(after: left) } else { settled() }
        }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }
}
