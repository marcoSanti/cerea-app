import Foundation

extension CereaClient {
    /// The server converts for up to 75 seconds, the wait for its turn included, and reads the
    /// file and sends the PDF besides.
    static let previewTimeout: TimeInterval = 150

    /// The server's PDF of one version of a Word, Excel or PowerPoint file, written to
    /// `destination`. Not read in pieces: the route takes no ranges.
    public func downloadFilePreview(_ ref: FileVersionRef, to destination: URL, mark: DownloadMark? = nil) async throws {
        let path = ["conversations", ref.conversationID, "files", ref.fileID, "versions", ref.versionID, "preview"]
        let (data, response) = try await perform(Call(path: path, query: [("leafId", ref.leaf)],
                                                      timeout: Self.previewTimeout))
        // A proxy's page is no PDF.
        guard response.statusCode == 200, data.prefix(5).elementsEqual("%PDF-".utf8) else {
            throw APIError.unreadable(status: response.statusCode)
        }
        let part = destination.deletingLastPathComponent()
            .appendingPathComponent(".cerea-" + UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: part) }
        try data.write(to: part)
        try await mark?(part)
        guard replaceFile(destination, with: part) else { throw CocoaError(.fileWriteUnknown) }
    }
}
