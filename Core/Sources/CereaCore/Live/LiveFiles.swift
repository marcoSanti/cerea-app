#if os(macOS) || os(Linux)
import Foundation

extension Account {
    func fetchThumbnails(_ messages: [LiveMessage]) {
        for message in messages {
            for case .images(let images) in message.blocks {
                for image in images where image.thumbnail == nil {
                    // Asked again when it failed (a few times) or was let go from memory.
                    guard let ref = image.ref, thumbnails[image.id] == nil, thumbnailsFailed[image.id, default: 0] < 3,
                          thumbnailsAsked.insert(image.id).inserted else { continue }
                    Task { [weak self] in
                        guard let self else { return }
                        let result = await attempt({
                            try await self.client.thumbnail(ref, size: .medium, contentKey: image.id, cache: nil)
                        })
                        thumbnailsAsked.remove(image.id)
                        switch result {
                        case .success(let data):
                            thumbnails[image.id] = data
                            // One too large to keep is not fetched over and over.
                            if thumbnails[image.id] == nil { thumbnailsFailed[image.id] = 3 }
                            changed()
                        case .failure: thumbnailsFailed[image.id, default: 0] += 1
                        case nil: break
                        }
                    }
                }
            }
        }
    }

    /// Downloads one version to `destination`; false when it could not. One at a time for each
    /// version, so that two never write the same partial file.
    func download(_ ref: FileVersionRef, to destination: URL, what: LiveNotice.What,
                  mark: DownloadMark? = nil) async -> Bool {
        let previous = downloading[ref.versionID]
        let task = Task { () -> Bool in
            _ = await previous?.value
            switch await self.attempt({ try await self.client.download(ref, to: destination, mark: mark) }) {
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
    public nonisolated static func fileName(_ name: String) -> String { safeFileName(name) }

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
        let quarantine = env.quarantine
        return await account.download(ref, to: destination, what: .download, mark: { try await quarantine($0) })
    }

    /// Reads the open chat again, after something was saved into it.
    public func reread() {
        guard let account, let chat = account.openChat else { return }
        account.refresh(chat)
    }

    /// A copy of the user's own to drag out or share: writable, marked as from the internet, in the
    /// app's folder, which is emptied at sign-out and at the next start.
    public func copy(named name: String, of data: Data) -> URL? {
        let folder = URL(fileURLWithPath: env.downloads).appendingPathComponent("copies")
            .appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent(Self.fileName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: file)
            try env.quarantine(file)
            return file
        } catch { return nil }
    }

    /// As `copy(named:of:)`, of a file that was fetched.
    public func copy(of source: URL, named name: String) -> URL? {
        let folder = URL(fileURLWithPath: env.downloads).appendingPathComponent("copies")
            .appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent(Self.fileName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: source, to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try env.quarantine(file)
            return file
        } catch { return nil }
    }

    /// Writes what the app made (an artifact, an export) where the user chose, marked in the same way.
    public func write(_ data: Data, to destination: URL) -> Bool {
        // Written and marked beside it first: what is there is replaced only by a marked file.
        let part = destination.deletingLastPathComponent().appendingPathComponent(".cerea-" + UUID().uuidString + ".part")
        do {
            try data.write(to: part)
            try env.quarantine(part)
            guard replaceFile(destination, with: part) else { throw CocoaError(.fileWriteUnknown) }
            return true
        } catch {
            try? FileManager.default.removeItem(at: part)
            show(.download, .other)
            return false
        }
    }

    private func marked(_ file: URL, what: LiveNotice.What) -> Bool {
        do {
            try env.quarantine(file)
            // The copy that is opened is the app's: another program must save elsewhere, or what the
            // user wrote would be replaced by the next Open and removed at sign-out.
            if what == .open { try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path) }
            return true
        } catch {
            try? FileManager.default.removeItem(at: file)
            show(what, .other)
            return false
        }
    }
}
#endif
