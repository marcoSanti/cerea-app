import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension CereaClient {
    private static let tus = ["Tus-Resumable": "1.0.0"]

    /// Starts an upload and gives its id. Keep the id: an interrupted upload goes on with it.
    /// `purpose` `code_output` is for a file a code run made, to answer that run with.
    public func createUpload(name: String, type: String, size: Int, purpose: String? = nil) async throws -> String {
        func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        var headers = Self.tus
        headers["Upload-Length"] = String(size)
        headers["Upload-Metadata"] = "filename \(base64(name)),filetype \(base64(type))"
            + (purpose.map { ",purpose \(base64($0))" } ?? "")
        let (_, response) = try await perform(Call(method: "POST", path: ["uploads"], headers: headers))
        guard response.statusCode == 201, let location = response.value(forHTTPHeaderField: "Location"),
              let id = location.split(separator: "/").last, !id.isEmpty else {
            throw APIError.unreadable(status: response.statusCode)
        }
        return String(id)
    }

    /// How many bytes the server has.
    public func uploadOffset(_ id: String) async throws -> Int { try await head(id).offset }

    private func head(_ id: String) async throws -> (offset: Int, length: Int?) {
        let (_, response) = try await perform(Call(method: "HEAD", path: ["uploads", id], headers: Self.tus))
        guard let offset = response.value(forHTTPHeaderField: "Upload-Offset").flatMap(Int.init) else {
            throw APIError.unreadable(status: response.statusCode)
        }
        return (offset, response.value(forHTTPHeaderField: "Upload-Length").flatMap(Int.init))
    }

    /// Sends bytes from `offset`; returns the new one.
    public func appendUpload(_ id: String, offset: Int, bytes: Data) async throws -> Int {
        var headers = Self.tus
        headers["Upload-Offset"] = String(offset)
        headers["Content-Type"] = "application/offset+octet-stream"
        let (_, response) = try await perform(Call(method: "PATCH", path: ["uploads", id], body: bytes,
                                                   headers: headers, timeout: 120))
        guard let now = response.value(forHTTPHeaderField: "Upload-Offset").flatMap(Int.init) else {
            throw APIError.unreadable(status: response.statusCode)
        }
        return now
    }

    public func upload(_ id: String) async throws -> Upload { try await decode(Call(path: ["uploads", id])) }

    /// Removes it. One a message used cannot be removed (`conflict`).
    public func cancelUpload(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["uploads", id], headers: Self.tus))
    }

    /// Sends a file, or the rest of it. A lost connection, a 503 or a 429 asks for the offset and
    /// goes on from there, up to `retries` times without any byte getting through. The upload stays
    /// on the server when this throws or is cancelled: call again with its id, or `cancelUpload` it.
    public func upload(file: URL, name: String, type: String, resuming id: String? = nil,
                       pieceBytes: Int = 1 << 20, retries: Int = 5, pacing: Pacing = .real, purpose: String? = nil,
                       created: (@Sendable (String) -> Void)? = nil,
                       progress: (@Sendable (_ sent: Int, _ total: Int) -> Void)? = nil) async throws -> Upload {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        let upload: String
        var offset: Int?
        if let id {
            upload = id
        } else {
            upload = try await createUpload(name: name, type: type, size: size, purpose: purpose)
            created?(upload)
            offset = 0
        }
        var failures = 0
        var reached = -1
        while true {
            try Task.checkCancellation()
            do {
                let at: Int
                if let offset {
                    at = offset
                } else {
                    let held = try await head(upload)
                    // Another file's upload must not be continued with this one's bytes.
                    if let length = held.length, length != size { throw APIError(status: 0, code: Open(.conflict)) }
                    at = held.offset
                }
                guard at >= 0, at <= size else { throw APIError.unreadable(status: 200) }
                offset = at
                if at > reached { (reached, failures) = (at, 0) }
                progress?(at, size)
                if at == size { break }
                try handle.seek(toOffset: UInt64(at))
                guard let piece = try handle.read(upToCount: min(pieceBytes, size - at)), !piece.isEmpty else {
                    throw APIError.unreadable(status: 0)
                }
                offset = try await appendUpload(upload, offset: at, bytes: piece)
            } catch {
                guard let wait = Self.resumable(error), failures < retries else { throw error }
                try await pacing.sleep(pacing.delay(asked: wait, attempt: failures))
                failures += 1
                offset = nil
            }
        }
        return try await self.upload(upload)
    }

    /// Nil: give up. Else what the server asked to wait, if it did.
    private static func resumable(_ error: any Error) -> TimeInterval?? {
        if let error = error as? SignInError, case .unavailable(let wait) = error { return .some(wait) }
        guard let error = error as? APIError else { return nil }
        // `conflict`: the server's offset is not where this thought it was.
        if (error.code == .conflict && error.status == 409) || [429, 502, 503, 504].contains(error.status) { return .some(error.retryAfter) }
        return nil
    }

    /// The words of a recording file (25 MB at most). Nothing is stored on the server.
    public func transcribe(file: URL, type: String) async throws -> String {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        // Not read into memory to be refused.
        guard size <= 25 << 20 else { throw APIError(status: 413, code: Open(.file_too_large)) }
        return try await transcribe(audio: Data(contentsOf: file), fileName: file.lastPathComponent, type: type)
    }

    /// The same for bytes already held.
    public func transcribe(audio: Data, fileName: String, type: String) async throws -> String {
        let boundary = "cerea-" + UUID().uuidString
        let safe = fileName.filter { !$0.isNewline && $0 != "\"" && $0 != "\\" }
        let safeType = type.filter { !$0.isNewline }
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: \(safeType)\r\n\r\n".utf8)
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        struct Answer: Decodable { var text: String }
        let answer: Answer = try await decode(Call(method: "POST", path: ["transcriptions"], body: body,
                                                   headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
                                                   timeout: 300))
        return answer.text
    }
}
