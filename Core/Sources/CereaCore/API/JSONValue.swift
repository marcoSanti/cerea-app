import Foundation

/// Any JSON value: what the contract leaves free-form (a tool's parameters, an update's payload).
public enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var object: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }
    public var array: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    public var int: Int? {
        switch self {
        case .int(let v): return v
        case .number(let v): return Int(exactly: v)
        default: return nil
        }
    }
    public subscript(_ key: String) -> JSONValue? { object?[key] }

    /// Nil when the value does not have that shape.
    public func decode<T: Decodable>(_ type: T.Type = T.self) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// A string that may gain values: `raw` is what came, `known` what this app understands of it.
public struct Open<Known: RawRepresentable & Sendable>: Hashable, Sendable, Codable, CustomStringConvertible
where Known.RawValue == String {
    public var raw: String
    public var known: Known? { Known(rawValue: raw) }
    public var description: String { raw }

    public init(raw: String) { self.raw = raw }
    public init(_ known: Known) { raw = known.rawValue }
    public init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }

    public static func == (a: Self, b: Self) -> Bool { a.raw == b.raw }
    public static func == (a: Self, b: Known) -> Bool { a.raw == b.rawValue }
    public func hash(into hasher: inout Hasher) { hasher.combine(raw) }
}

/// A list that keeps its good items when one cannot be read, and is empty when missing.
@propertyWrapper public struct Lossy<Element: Decodable>: Decodable {
    public var wrappedValue: [Element]
    public init(wrappedValue: [Element]) { self.wrappedValue = wrappedValue }

    private struct Item: Decodable {
        var value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        wrappedValue = c.decodeNil() ? [] : try c.decode([Item].self).compactMap(\.value)
    }
}

extension Lossy: Sendable where Element: Sendable {}
extension Lossy: Equatable where Element: Equatable {}
extension Lossy: Hashable where Element: Hashable {}

extension KeyedDecodingContainer {
    public func decode<E>(_ type: Lossy<E>.Type, forKey key: Key) throws -> Lossy<E> {
        try decodeIfPresent(type, forKey: key) ?? Lossy(wrappedValue: [])
    }
}

/// A count the contract types as `number`: a fraction is rounded, not refused.
@propertyWrapper public struct Whole: Decodable, Hashable, Sendable {
    public var wrappedValue: Int?
    public init(wrappedValue: Int?) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        let value = try? decoder.singleValueContainer().decode(Double.self)
        wrappedValue = value.flatMap { Int(exactly: $0.rounded()) }
    }
}

/// A field worth less than the object that holds it: nil when it cannot be read.
@propertyWrapper public struct Soft<Value: Decodable>: Decodable {
    public var wrappedValue: Value?
    public init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try? Value(from: decoder) }
}

extension Soft: Sendable where Value: Sendable {}
extension Soft: Equatable where Value: Equatable {}
extension Soft: Hashable where Value: Hashable {}

extension KeyedDecodingContainer {
    public func decode(_ type: Whole.Type, forKey key: Key) throws -> Whole {
        try decodeIfPresent(type, forKey: key) ?? Whole(wrappedValue: nil)
    }

    public func decode<V>(_ type: Soft<V>.Type, forKey key: Key) throws -> Soft<V> {
        try decodeIfPresent(type, forKey: key) ?? Soft(wrappedValue: nil)
    }
}
