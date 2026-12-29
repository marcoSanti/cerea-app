import AppKit
import CereaCore
import SwiftUI

/// Full Screen for a page, Present for a deck; with more than one screen it asks which.
struct PresentButton: View {
    let slides: Bool
    let start: (NSScreen?) -> Void

    private var label: String { slides ? L("Present") : L("Full Screen") }
    private var symbol: String { slides ? "play.rectangle" : "rectangle.inset.filled" }

    var body: some View {
        if NSScreen.screens.count > 1 {
            Menu {
                ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                    Button(L("On \(screen.localizedName)")) { start(screen) }
                }
            } label: {
                Image(systemName: symbol).textFont(12)
            }
            .menuStyle(.borderlessButton).fixedSize().frame(height: 24)
            .help(label).accessibilityLabel(label)
        } else {
            IconButton(symbol: symbol, label: label, size: 12) { start(nil) }
        }
    }
}

/// A page or deck alone on a screen, in the same closed view as in the panel. A deck's own keys move
/// through it; Escape ends it.
@MainActor
final class Presentation: NSObject, NSWindowDelegate {
    private static var current: Presentation?
    private var window: NSWindow?
    private weak var before: NSWindow?

    /// Closes what is presented: its account is gone.
    static func end() { current?.window?.close() }

    static func start(store: MacStore, kind: ArtifactKind, content: String, title: String, on screen: NSScreen?,
                      slide: [Int]?) {
        current?.window?.close()
        let presentation = Presentation()
        presentation.before = NSApp.keyWindow
        guard let screen = screen ?? NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let window = PresentationWindow(contentRect: screen.visibleFrame, styleMask: [.titled, .closable, .resizable],
                                        backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.setFrame(screen.visibleFrame, display: false)
        let handle = SealedPageHandle()
        handle.start = slide
        handle.takesKeyboard = true
        window.contentView = NSHostingView(rootView:
            SealedArtifactPane(store: store, kind: kind, content: content, handle: handle)
                .background(Color.white))
        window.delegate = presentation
        presentation.window = window
        current = presentation
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // The page goes with its view.
        window?.contentView = nil
        window?.delegate = nil
        window = nil
        before?.makeKeyAndOrderFront(nil)
        if Self.current === self { Self.current = nil }
    }
}

private final class PresentationWindow: NSWindow {
    /// Escape is the window's: the page would use it for itself.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil { return close() }
        super.sendEvent(event)
    }
}
