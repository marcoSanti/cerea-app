import AppKit
import CereaCore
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
            // A stack of one: the pointer is followed by something that stays when the text is rebuilt.
            ZStack {
                if on { content.textSelection(.enabled) } else { content }
            }
            .contentShape(Rectangle())
            .onHover { over in SelectionPointer.shared.hover(id, over) { on = $0 } }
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
    private weak var heldWindow: NSWindow?
    private var watching = false
    private var lastScroll = Date.distantPast
    private var waiting = false
    /// A scroll has ended when nothing of it came for this long, seconds.
    private static let still = 0.15

    func hover(_ id: Namespace.ID, _ over: Bool, set: @escaping (Bool) -> Void) {
        watch()
        if over {
            turn[id] = set
            state.entered(id)
        } else {
            state.left(id)
        }
        apply()
    }

    func gone(_ id: Namespace.ID) {
        state.gone(id)
        apply()
    }

    private func apply() {
        let wanted = state.selectable
        if wanted != on {
            for id in on.subtracting(wanted) { turn[id]?(false) }
            for id in wanted.subtracting(on) { turn[id]?(true) }
            on = wanted
        }
        if turn.count > on.count + 1 { turn = turn.filter { on.contains($0.key) || $0.key == state.under } }
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        // For as long as the app runs.
        _ = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown,
                                                        .scrollWheel, .keyDown]) { [weak self] event in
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
        case .mouseMoved:
            guard state.scrolling || state.pointed != state.under else { return }
            state.moved()
        case .leftMouseDown, .rightMouseDown:
            // A scroller moves the view and leaves a selection as it is.
            if event.window?.contentView?.hitTest(event.locationInWindow) is NSScroller { return }
            // Nor does a press in another window, on no text.
            if state.under == nil, event.window !== heldWindow { return }
            state.pressed()
            heldWindow = event.window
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
