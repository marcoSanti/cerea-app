import Foundation

/// A failed reply that asking again cannot fix, read from the provider's words as the web interface
/// reads them.
public enum Refusals {
    public enum Provider: Equatable, Sendable { case credit, key }

    public static func provider(_ message: String) -> Provider? {
        func has(_ pattern: String, in text: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let text = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        if text.isEmpty || has(#"^(?:\d{3}\s+)?Quota exceeded\."#, in: text) { return nil }
        let status = text.range(of: #"^\d{3}\b"#, options: .regularExpression).map { String(text[$0]) }
        if let status, !["400", "401", "402", "403", "429"].contains(status) { return nil }
        if has(#"insufficient[\s_-]*(?:balance|funds|credits?|quota)|out of (?:credits?|funds)|(?:credit|account) balance is too low|no (?:remaining )?credits?|exceeded your current quota|payment required|billing (?:hard )?limit|(?:add|purchase) (?:more )?credits|top up|run out of credits?|insufficient_quota"#, in: text) {
            return .credit
        }
        if status == nil || status == "401" || status == "403",
           has(#"invalid[\s_-]*api[\s_-]*key|incorrect api key|api key (?:is )?(?:invalid|not valid|expired|revoked)|invalid x-api-key|authentication[\s_-]*error|unauthorized|invalid (?:authentication|bearer|token)|permission[\s_-]*denied"#, in: text) {
            return .key
        }
        return nil
    }

    /// The thinking levels a provider says it takes, when it refused one. Empty when it names none;
    /// nil when the failure is about something else.
    public static func effort(_ message: String) -> [String]? {
        let text = String(message.prefix(4000)).lowercased()
        func first(_ pattern: String) -> Range<String.Index>? { text.range(of: pattern, options: .regularExpression) }
        guard first("reasoning[_ ]effort") != nil,
              first("unsupported|invalid|not supported|expected|supported values|(?:must|should) be one of|unknown") != nil
        else { return nil }
        guard let lead = first(#"(?:expected|supported values(?: are)?|(?:must|should) be one of|one of)\s*[:=]?"#) else { return [] }
        let tail = String(text[lead.upperBound...])
        let order = ["off", "none", "minimal", "low", "medium", "high", "xhigh", "max"]
        let words = Set(tail.split { !$0.isLetter }.map(String.init))
        return order.filter(words.contains).map { $0 == "none" ? "off" : $0 }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
