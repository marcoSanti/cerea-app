import CereaCore
import Foundation

/// "Paste long text into the message" in Settings. Off: a long paste is attached as a file.
extension LongPaste {
    static let directKey = "directPaste"

    static func attaches(_ text: String) -> Bool {
        !AppDefaults.current.bool(forKey: directKey) && isLong(text)
    }

    static func fileName(_ text: String) -> String {
        L("Pasted text") + (isJSON(text) ? ".json" : ".txt")
    }
}
