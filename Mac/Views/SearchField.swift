import AppKit
import SwiftUI

/// The system search field, which a menu command can focus.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focus: Int
    /// Return.
    var submit: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.controlSize = .large
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel(placeholder)
        context.coordinator.focus = focus
        // A new window hands the keyboard to its first field: here that is the composer's to take.
        field.refusesFirstResponder = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak field] in field?.refusesFirstResponder = false }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.submit = submit
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focus != focus {
            context.coordinator.focus = focus
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
            // A sidebar that was hidden is still sliding in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var focus = 0
        var submit: (() -> Void)?
        init(text: Binding<String>) { self.text = text }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), let submit else { return false }
            submit()
            return true
        }
        func controlTextDidChange(_ note: Notification) {
            text.wrappedValue = (note.object as? NSSearchField)?.stringValue ?? ""
        }
    }
}
