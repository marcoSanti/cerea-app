#if os(macOS) || os(Linux)
import Foundation

extension PageContext {
    /// The server's PDF for `request`, kept in the app's downloads folder by version and content.
    /// Nil when there is nothing to say: the account is gone, its sign-in ended, or the view left.
    public func officePreview(_ request: OfficePreview.Request) async -> OfficePreview.Answer? {
        guard !closed else { return nil }
        let version = scratch.appendingPathComponent(safeFileName(request.ref.versionID))
        let folder = version.appendingPathComponent("preview")
        let destination = folder.appendingPathComponent(Digest256.hex(of: Data(request.content.utf8)) + ".pdf")
        if FileManager.default.fileExists(atPath: destination.path) { return .made(destination) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try await client.downloadFilePreview(request.ref, to: destination, mark: marking)
            // Signed out meanwhile: nothing of that account stays.
            guard !closed else {
                try? FileManager.default.removeItem(at: version)
                return nil
            }
            return .made(destination)
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) else { return nil }
            switch error as? SignInError {
            case .signInRequired, .notSignedIn:
                // The engine acts on it, as after any other request.
                _ = await attempt { throw error } as Result<Bool, LiveProblem>?
                return nil
            default:
                return OfficePreview.answer(for: error)
            }
        }
    }
}
#endif
