import AppKit
import SwiftUI

/// A title edited in its row. It takes the keyboard itself, also in a sidebar that is still sliding
/// in; Return or leaving keeps the text, Escape drops it.
struct RenameField: NSViewRepresentable {
    let title: String
    let label: String
    let size: CGFloat
    /// The new text, or nil for Escape.
    let done: (String?) -> Void

    func makeNSView(context: Context) -> Field {
        let field = Field(string: title)
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: size)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.done = done
        field.font = .systemFont(ofSize: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Field: NSTextField {
        /// One run of asking for each time the row comes into a window: SwiftUI can take it out and
        /// put it back while the sidebar opens.
        private var asking = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            asking += 1
            guard window != nil else { return }
            let run = asking
            DispatchQueue.main.async { [weak self] in self?.take(run, tries: 25, held: 0) }
        }

        /// A sidebar that was hidden can refuse, or drop the keyboard again as it slides in: this
        /// asks until the field has kept it for a second.
        private func take(_ run: Int, tries: Int, held: Int) {
            guard run == asking, tries > 0, held < 5, let window else { return }
            let has = currentEditor() != nil
            if !has {
                window.makeFirstResponder(self)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.take(run, tries: tries - 1, held: has ? held + 1 : 0)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var done: (String?) -> Void
        private var finished = false
        init(done: @escaping (String?) -> Void) { self.done = done }

        private func finish(_ text: String?) {
            guard !finished else { return }
            finished = true
            done(text)
        }

        func controlTextDidEndEditing(_ note: Notification) {
            finish((note.object as? NSTextField)?.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) { finish(nil) }
            else if selector == #selector(NSResponder.insertNewline(_:)) { finish(control.stringValue) }
            else { return false }
            return true
        }
    }
}
