import Foundation

/// Decodes JSON that may hold half of a surrogate pair (`\ud83d` alone), as text cut in the middle
/// of an emoji does. Such an escape becomes U+FFFD: as it is, the decoder refuses the string, and
/// the event or the part that holds it is lost.
func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    try JSONDecoder().decode(T.self, from: repairingLoneSurrogates(data))
}

/// The same bytes unless an escape is a lone half.
func repairingLoneSurrogates(_ data: Data) -> Data {
    let backslash = UInt8(ascii: "\\")
    guard data.contains(backslash) else { return data }
    var bytes = [UInt8](data)
    /// The code unit of a `\uXXXX` at `i`.
    func unit(at i: Int) -> UInt16? {
        guard i + 6 <= bytes.count, bytes[i] == backslash, bytes[i + 1] == UInt8(ascii: "u") else { return nil }
        return UInt16(String(decoding: bytes[(i + 2)..<(i + 6)], as: UTF8.self), radix: 16)
    }
    var i = 0, changed = false
    while i < bytes.count {
        guard bytes[i] == backslash else { i += 1; continue }
        guard let first = unit(at: i) else { i += 2; continue }
        if 0xD800...0xDBFF ~= first, let second = unit(at: i + 6), 0xDC00...0xDFFF ~= second {
            i += 12
            continue
        }
        if 0xD800...0xDFFF ~= first {
            bytes.replaceSubrange((i + 2)..<(i + 6), with: Array("fffd".utf8))
            changed = true
        }
        i += 6
    }
    return changed ? Data(bytes) : data
}
