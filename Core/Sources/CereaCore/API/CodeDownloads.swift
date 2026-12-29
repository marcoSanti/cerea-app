import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Marks a file that was downloaded, while it still has its temporary name: one that can't be marked
/// never takes the place of what is there.
public typealias DownloadMark = @Sendable (_ file: URL) async throws -> Void

/// The system's rename: atomic, and it replaces what is there.
func replaceFile(_ destination: URL, with file: URL) -> Bool {
    rename(file.path, destination.path) == 0
}

extension CereaClient {
    /// A file, or a folder as a zip, written to `destination` as it arrives. The server breaks the
    /// connection off when the file changes on the way: what arrived is removed.
    public func downloadWorkspaceFile(computer: String, workspace: String, path: String, zip: Bool,
                                      to destination: URL, mark: DownloadMark? = nil,
                                      progress: (@Sendable (_ received: Int) -> Void)? = nil) async throws {
        try await download(downloadCall(computer: computer, workspace: workspace, path: path, zip: zip),
                           to: destination, mark: mark, progress: progress)
    }

    /// One version of a file a session showed.
    public func downloadAgentArtifact(id: String, version: String, to destination: URL,
                                      mark: DownloadMark? = nil) async throws {
        try await download(Call(path: ["agents", "artifacts", id, "versions", version, "content"], timeout: 3600),
                           to: destination, mark: mark, progress: nil)
    }

    private func download(_ call: Call, to destination: URL, mark: DownloadMark?,
                          progress: (@Sendable (_ received: Int) -> Void)?) async throws {
        let transport = StreamTransport(trust: session.trust)
        defer { transport.invalidate() }
        var refused: String?
        for _ in 0..<2 {
            let asked = try await request(call)
            let signed = try await session.authorised(asked, refused: refused)
            let (response, body) = try await transport.open(signed.request)
            guard response.statusCode == 200 else {
                var data = Data()
                for try await chunk in body {
                    data.append(chunk)
                    if data.count > 65_536 { break }
                }
                let problem = APIError.from(status: response.statusCode, data: data, retryAfter: nil)
                if response.statusCode == 401 {
                    if problem.code == .reauth_required {
                        throw SignInError.reauthRequired(Reauthentication(maxAge: SignInSession.maxAge(response),
                                                                          signInID: signed.signInID))
                    }
                    if refused == nil { refused = signed.token; continue }
                }
                throw problem
            }
            // A name of its own: nothing of the user's beside the destination is touched.
            let part = destination.deletingLastPathComponent()
                .appendingPathComponent(".cerea-" + UUID().uuidString + ".part")
            let files = FileManager.default
            guard files.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            var done = false
            defer { if !done { try? files.removeItem(at: part) } }
            let handle = try FileHandle(forWritingTo: part)
            defer { try? handle.close() }
            var received = 0
            for try await chunk in body {
                try handle.write(contentsOf: chunk)
                received += chunk.count
                progress?(received)
            }
            // A connection broken off short of the length it named.
            let length = response.value(forHTTPHeaderField: "Content-Length").flatMap { Int($0) }
            if let length, length != received { throw SignInError.unavailable(retryAfter: nil) }
            try handle.close()
            try await mark?(part)
            // What is there is replaced only now, in one step.
            guard replaceFile(destination, with: part) else { throw CocoaError(.fileWriteUnknown) }
            done = true
            return
        }
        throw APIError(status: 401, code: Open(.invalid_token))
    }
}
