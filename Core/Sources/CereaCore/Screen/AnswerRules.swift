import Foundation

/// Whether a question's fields are filled in enough to send.
/// What a form's field allows, as the server or the connector says.
public struct AnswerLimits: Equatable, Sendable {
    /// `email`, `uri`, `date` or `date-time`.
    public var format: String?
    public var number = false
    public var integer = false
    public var minimum: Double?
    public var maximum: Double?
    public var minLength: Int?
    public var maxLength: Int?
    public var minItems: Int?
    public var maxItems: Int?
    public init(format: String? = nil, number: Bool = false, integer: Bool = false, minimum: Double? = nil,
                maximum: Double? = nil, minLength: Int? = nil, maxLength: Int? = nil,
                minItems: Int? = nil, maxItems: Int? = nil) {
        self.format = format; self.number = number; self.integer = integer
        self.minimum = minimum; self.maximum = maximum
        self.minLength = minLength; self.maxLength = maxLength
        self.minItems = minItems; self.maxItems = maxItems
    }
}

/// Why what was filled in cannot be sent.
public enum AnswerProblem: Equatable, Sendable {
    case notMail, notAddress, notDate, notNumber, notWhole
    case below(Double), above(Double)
    case tooShort(Int), tooLong(Int)
    case tooFew(Int), tooMany(Int)
}

public enum AnswerRules {
    /// The most "Something else" takes, in the units the server counts (UTF-16).
    public static let maxOtherLength = 200

    /// As much of `text` as fits in `length` UTF-16 units, no character cut in two.
    public static func limited(_ text: String, to length: Int = maxOtherLength) -> String {
        guard text.utf16.count > length else { return text }
        var used = 0
        return String(text.prefix { used += $0.utf16.count; return used <= length })
    }

    /// The number typed in a field, by the user's way of writing one. A grouped form such as "1,000"
    /// is no number: what it means depends on who reads it. A point is read as the decimal mark
    /// everywhere, as servers write it, unless it groups thousands there.
    public static func number(_ text: String, locale: Locale = .current) -> Double? {
        var out = text.trimmingCharacters(in: .whitespaces)
        let decimal = locale.decimalSeparator ?? "."
        if let group = locale.groupingSeparator, !group.isEmpty, group != decimal {
            let grouped = "^[+-]?[1-9][0-9]{0,2}(\(NSRegularExpression.escapedPattern(for: group))[0-9]{3})+"
                + "(\(NSRegularExpression.escapedPattern(for: decimal))[0-9]*)?$"
            if out.range(of: grouped, options: .regularExpression) != nil { return nil }
        }
        out = out.replacingOccurrences(of: decimal, with: ".")
        let plain = #"^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$"#
        guard out.range(of: plain, options: .regularExpression) != nil, let value = Double(out), value.isFinite else { return nil }
        return value
    }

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

    /// What is wrong with what was chosen or typed. An empty answer has nothing wrong with it:
    /// whether one is needed is `complete`'s to say.
    public static func problem(_ values: [String], _ limits: AnswerLimits, locale: Locale = .current) -> AnswerProblem? {
        let filled = values.filter { !$0.allSatisfy(\.isWhitespace) }
        guard let first = filled.first else { return nil }
        if let most = limits.maxItems, filled.count > most { return .tooMany(most) }
        if let least = limits.minItems, filled.count < least { return .tooFew(least) }
        if limits.number {
            guard let number = number(first, locale: locale) else { return .notNumber }
            if limits.integer, number != number.rounded() { return .notWhole }
            if let least = limits.minimum, number < least { return .below(least) }
            if let most = limits.maximum, number > most { return .above(most) }
            return nil
        }
        if let least = limits.minLength, first.count < least { return .tooShort(least) }
        if let most = limits.maxLength, first.count > most { return .tooLong(most) }
        switch limits.format {
        case "email":
            let parts = first.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !first.contains(where: \.isWhitespace)
            else { return .notMail }
        case "uri":
            guard let url = URL(string: first), let scheme = url.scheme, !scheme.isEmpty,
                  !first.contains(where: \.isWhitespace) else { return .notAddress }
        case "date": if date(first, time: false) == nil { return .notDate }
        case "date-time": if date(first, time: true) == nil { return .notDate }
        default: break
        }
        return nil
    }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    /// A field's value as a date: `yyyy-MM-dd`, or with `time` an RFC 3339 moment.
    public static func date(_ text: String, time: Bool) -> Date? {
        if time { return parseDate(text) }
        return text.count == 10 ? dayFormatter().date(from: text) : nil
    }

    /// A date as a field sends it.
    public static func text(_ date: Date, time: Bool) -> String {
        if !time { return dayFormatter().string(from: date) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
