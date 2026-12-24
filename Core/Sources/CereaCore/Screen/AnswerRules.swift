import Foundation

/// Whether a question's fields are filled in enough to send.
public enum AnswerRules {
    public static func isFilled(_ values: [String]) -> Bool {
        values.contains { !$0.allSatisfy(\.isWhitespace) }
    }

    /// Every required field has an answer, and no "Something else" is chosen and left empty.
    /// `values` holds what is chosen or typed, by field id; `others` what is typed for the fields
    /// whose "Something else" is chosen.
    public static func complete(required: [String], values: [String: [String]], others: [String] = []) -> Bool {
        required.allSatisfy { isFilled(values[$0] ?? []) } && others.allSatisfy { isFilled([$0]) }
    }

    /// Where an arrow key goes in a radio group: the next or the one before, stopping at the ends.
    public static func neighbour(of option: String, in options: [String], forward: Bool) -> String? {
        guard let i = options.firstIndex(of: option) else { return nil }
        let next = i + (forward ? 1 : -1)
        return options.indices.contains(next) ? options[next] : nil
    }
}
