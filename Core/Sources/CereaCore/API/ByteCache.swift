import Foundation

/// Bytes in memory up to a size; the least recently used go first.
public final class ByteCache: @unchecked Sendable {
    public let limit: Int
    private let lock = NSLock()
    private var entries: [String: (data: Data, used: Int)] = [:]
    private var size = 0
    private var tick = 0

    public init(limit: Int = 32 * 1024 * 1024) { self.limit = limit }

    public var byteCount: Int { lock.lock(); defer { lock.unlock() }; return size }

    public subscript(_ key: String) -> Data? {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let entry = entries[key] else { return nil }
            tick += 1
            entries[key] = (entry.data, tick)
            return entry.data
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let old = entries.removeValue(forKey: key) { size -= old.data.count }
            // One larger than the whole cache is not kept.
            guard let data = newValue, data.count <= limit else { return }
            tick += 1
            entries[key] = (data, tick)
            size += data.count
            while size > limit, let oldest = entries.min(by: { $0.value.used < $1.value.used }) {
                size -= oldest.value.data.count
                entries[oldest.key] = nil
            }
        }
    }

    public func removeAll() { lock.lock(); entries = [:]; size = 0; lock.unlock() }
}
