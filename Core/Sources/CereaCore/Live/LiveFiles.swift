#if os(macOS) || os(Linux)
import Foundation

extension Account {
    func fetchThumbnails(_ messages: [LiveMessage]) {
        for message in messages {
            for case .images(let images) in message.blocks {
                for image in images where image.thumbnail == nil {
                    // Asked again when it failed (a few times) or was let go from memory.
                    guard let ref = image.ref, thumbnails[ref.versionID] == nil, thumbnailsFailed[ref.versionID, default: 0] < 3,
                          thumbnailsAsked.insert(ref.versionID).inserted else { continue }
                    Task { [weak self] in
                        guard let self else { return }
                        // Kept by the client in the same cache, under its own key too.
                        let cache = ByteCache(limit: 4 << 20)
                        let result = await attempt({
                            try await self.client.thumbnail(ref, size: .medium, contentKey: ref.versionID, cache: cache)
                        })
                        thumbnailsAsked.remove(ref.versionID)
                        switch result {
                        case .success(let data):
                            thumbnails[ref.versionID] = data
                            // One too large to keep is not fetched over and over.
                            if thumbnails[ref.versionID] == nil { thumbnailsFailed[ref.versionID] = 3 }
                            changed()
                        case .failure: thumbnailsFailed[ref.versionID, default: 0] += 1
                        case nil: break
                        }
                    }
                }
            }
        }
    }

    /// Downloads one version to `destination`; false when it could not. One at a time for each
    /// version, so that two never write the same partial file.
    func download(_ ref: FileVersionRef, to destination: URL, what: LiveNotice.What) async -> Bool {
        let previous = downloading[ref.versionID]
        let task = Task { () -> Bool in
            _ = await previous?.value
            switch await self.attempt({ try await self.client.download(ref, to: destination) }) {
            case .success:
                return true
            case .failure(let error):
                self.engine.show(what, self.engine.problem(error))
                return false
            case nil: return false
            }
        }
        downloading[ref.versionID] = task
        let done = await task.value
        if downloading[ref.versionID] == task { downloading[ref.versionID] = nil }
        return done
    }
}

extension ChatEngine {
    /// A name from the server, as one safe file name.
    public nonisolated static func fileName(_ name: String) -> String {
        var out = String(name.map { "/\\:".contains($0) || $0.isNewline ? "_" : $0 })
            .filter { $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.properties.generalCategory != .format } }
        while out.hasPrefix(".") { out.removeFirst() }
        // A name may be 255 bytes; a partial download adds its own ending. The end, with the type, stays.
        while out.utf8.count > 200 { out.removeFirst() }
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "file" : out
    }

    /// The file, downloaded into the app's own private folder, marked as from the internet and ready
    /// to be opened. Nil when it could not be marked.
    public func fetch(_ file: LiveFile) async -> URL? {
        guard let account, let ref = file.ref else { return nil }
        let folder = URL(fileURLWithPath: env.downloads).appendingPathComponent(Self.fileName(ref.versionID))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let destination = folder.appendingPathComponent(Self.fileName(file.name))
        let done = await account.download(ref, to: destination, what: .open)
        // Signed out meanwhile: nothing of that account stays.
        guard !account.closed else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return done && marked(destination, what: .open) ? destination : nil
    }

    /// Saves the file where the user chose, marked in the same way.
    public func save(_ file: LiveFile, to destination: URL) async -> Bool {
        guard let account, let ref = file.ref else { return false }
        guard await account.download(ref, to: destination, what: .download) else { return false }
        return marked(destination, what: .download)
    }

    private func marked(_ file: URL, what: LiveNotice.What) -> Bool {
        do {
            try env.quarantine(file)
            return true
        } catch {
            try? FileManager.default.removeItem(at: file)
            show(what, .other)
            return false
        }
    }
}
#endif
