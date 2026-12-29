import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One version of a chat's file.
public struct FileVersionRef: Hashable, Sendable {
    public var conversationID: String
    public var fileID: String
    public var versionID: String
    /// The leaf the ids were read with.
    public var leaf: String?
    public init(conversationID: String, fileID: String, versionID: String, leaf: String? = nil) {
        self.conversationID = conversationID; self.fileID = fileID; self.versionID = versionID; self.leaf = leaf
    }

    var path: [String] { ["conversations", conversationID, "files", fileID, "versions", versionID, "content"] }
}

extension CereaClient {
    public enum ThumbnailSize: Int, Sendable { case small = 160, medium = 320, large = 640 }

    /// A thumbnail of an image. `contentKey` (of the version) tells a rewritten version apart.
    public func thumbnail(_ ref: FileVersionRef, size: ThumbnailSize, contentKey: String,
                          cache: ByteCache? = nil) async throws -> Data {
        let key = "\(ref.versionID)\n\(contentKey)\n\(size.rawValue)"
        if let held = cache?[key] { return held }
        let (data, response) = try await perform(Call(path: ref.path,
                                                      query: [("leafId", ref.leaf), ("thumb", String(size.rawValue))]))
        guard response.statusCode == 200 else { throw APIError.unreadable(status: response.statusCode) }
        cache?[key] = data
        return data
    }

    /// Downloads to `destination` in pieces, so memory stays small. What is already there of an
    /// interrupted download (`destination` + ".part") is kept while the content has not changed.
    /// Returns the ETag. With `ifNoneMatch` naming the content, and the file there, nothing is read.
    @discardableResult
    public func download(_ ref: FileVersionRef, to destination: URL, ifNoneMatch: String? = nil,
                         pieceBytes: Int = 1 << 20, mark: DownloadMark? = nil,
                         progress: (@Sendable (_ received: Int, _ total: Int) -> Void)? = nil) async throws -> String? {
        let files = FileManager.default
        let part = destination.appendingPathExtension("part"), tag = destination.appendingPathExtension("part-etag")
        var held = files.fileExists(atPath: part.path)
            ? ((try? files.attributesOfItem(atPath: part.path)[.size]) as? Int ?? 0) : 0
        var etag = held > 0 ? (try? String(contentsOf: tag, encoding: .utf8)) : nil
        if etag == nil { held = 0 }
        var changes = 0
        while true {
            try Task.checkCancellation()
            // No `If-Range`: a changed file would come whole, and be read into memory. The `ETag`
            // of each piece is compared instead.
            var headers = ["Range": "bytes=\(held)-\(held + pieceBytes - 1)"]
            if held == 0, let ifNoneMatch, files.fileExists(atPath: destination.path) { headers["If-None-Match"] = ifNoneMatch }
            let (data, response) = try await session.send(try await request(Call(path: ref.path, query: [("leafId", ref.leaf)],
                                                                                 headers: headers)))
            switch response.statusCode {
            case 304:
                return ifNoneMatch
            case 200:
                // The whole file, as for an empty one.
                try data.write(to: part)
                etag = response.value(forHTTPHeaderField: "Etag")
                progress?(data.count, data.count)
                try await finish(part, tag, destination, mark: mark)
                return etag
            case 206:
                guard let range = Self.contentRange(response), range.start == held, range.end - range.start + 1 == data.count,
                      !data.isEmpty else { throw APIError.unreadable(status: 206) }
                let now = response.value(forHTTPHeaderField: "Etag")
                if held == 0 {
                    etag = now
                    try data.write(to: part)
                    try (now ?? "").write(to: tag, atomically: true, encoding: .utf8)
                } else {
                    // A piece of other content must not be joined to what is held.
                    guard now == etag else { (held, etag, changes) = (0, nil, changes + 1); try restart(changes); continue }
                    let file = try FileHandle(forWritingTo: part)
                    defer { try? file.close() }
                    try file.truncate(atOffset: UInt64(held))
                    try file.seek(toOffset: UInt64(held))
                    try file.write(contentsOf: data)
                }
                held += data.count
                progress?(held, range.total)
                if held >= range.total {
                    try await finish(part, tag, destination, mark: mark)
                    return etag
                }
                // Without a validator the pieces cannot be trusted to belong together.
                if etag == nil { throw APIError.unreadable(status: 206) }
            case 416 where held > 0:
                (held, etag, changes) = (0, nil, changes + 1)
                try restart(changes)
            default:
                throw APIError.from(status: response.statusCode, data: data, retryAfter: retryAfter(response))
            }
        }
    }

    private func restart(_ changes: Int) throws {
        if changes > 3 { throw APIError(status: 0, code: Open(.conflict)) }
    }

    private func finish(_ part: URL, _ tag: URL, _ destination: URL, mark: DownloadMark?) async throws {
        let files = FileManager.default
        try? files.removeItem(at: tag)
        do {
            try await mark?(part)
        } catch {
            try? files.removeItem(at: part)
            throw error
        }
        // Atomic replace on POSIX so a failed rename never deletes an existing destination file.
        #if canImport(Darwin)
        let rc = Darwin.rename(part.path, destination.path)
        #elseif canImport(Glibc)
        let rc = Glibc.rename(part.path, destination.path)
        #endif
        if rc != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// `bytes start-end/total`.
    static func contentRange(_ response: HTTPURLResponse) -> (start: Int, end: Int, total: Int)? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range"), value.hasPrefix("bytes ") else { return nil }
        let numbers = value.dropFirst(6).split { $0 == "-" || $0 == "/" }.compactMap { Int($0) }
        guard numbers.count == 3, numbers[0] <= numbers[1], numbers[1] < numbers[2] else { return nil }
        return (numbers[0], numbers[1], numbers[2])
    }
}
