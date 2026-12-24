import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One server's sign-in as it is kept.
struct SignInEntry: Codable, Equatable, Redacted, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var refreshAt: Date
    var signInID: String
    var clientID: String
    var deviceName: String
    var account: SignInAccount?
    /// The server refused the refresh token. The entry stays, to compare the next account with.
    var ended: Bool = false
}

/// The tokens of every server, in one 0600 file in a 0700 directory of its own. A file and not the
/// keychain, which asks the user again after each unsigned update. One process at a time: nothing
/// locks the file against another.
public final class TokenStore: Sendable {
    /// Serialises read-change-write of every store in this process.
    static let lock = NSLock()
    /// Runs between the read and the write of `set`, for the tests.
    var writing: (@Sendable () -> Void)? {
        get { hook.value }
        set { hook.value = newValue }
    }
    private let hook = Hook()

    private final class Hook: @unchecked Sendable { var value: (@Sendable () -> Void)? }
    public let directory: String
    private let file: String
    private var path: String { directory + "/" + file }

    /// `directory` is the store's own: it is made private.
    public init(directory: String) { self.directory = directory; file = "tokens.json" }

    /// Another file kept the same way.
    init(directory: String, file: String) { self.directory = directory; self.file = file }

    /// A plain value of the file, by key.
    func text(_ key: String) throws -> String? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try read()[key] as? String
    }

    func setText(_ value: String?, for key: String) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var all = try read()
        all[key] = value
        try write(all)
    }

    /// Moves a server's entry in one write, so that it is never in both places or neither.
    func move(_ server: String, to other: String) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var all = try read()
        guard let value = all.removeValue(forKey: server) else { return }
        all[other] = value
        try write(all)
    }

    func entry(_ server: String) throws -> SignInEntry? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try read()[server].flatMap(Self.decode)
    }

    /// Nil removes the server's entry.
    func set(_ entry: SignInEntry?, for server: String) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var all = try read()
        all[server] = try entry.map {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
        }
        writing?()
        try write(all)
    }

    private static func decode(_ value: Any) -> SignInEntry? {
        guard value is [String: Any], let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(SignInEntry.self, from: data)
    }

    private func prepare() throws {
        do {
            try PrivateDirectory.ensure(directory)
        } catch {
            throw SignInError.storage("its directory is not private")
        }
    }

    /// Each server's entry as JSON, so one this version cannot read is written back as it was.
    private func read() throws -> [String: Any] {
        try prepare()
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return [:] }
            throw SignInError.storage("the token file cannot be opened safely")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw SignInError.storage("the token file is not this user's own file")
        }
        if info.st_mode & 0o077 != 0, fchmod(fd, 0o600) != 0 { throw SignInError.storage("the token file is not private") }
        guard let data = try? file.readToEnd() ?? Data() else { throw SignInError.storage("the token file cannot be read") }
        // A damaged file holds nothing that can be used: signing in again replaces it.
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Written whole beside the file and renamed over it; private from the moment it exists.
    private func write(_ all: [String: Any]) throws {
        let failed = SignInError.storage("the token file cannot be written")
        let data: Data
        do { data = try JSONSerialization.data(withJSONObject: all) } catch { throw failed }
        let tmp = directory + "/.tokens-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw failed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            guard fchmod(fd, 0o600) == 0 else { throw failed }
            try file.synchronize()
            guard rename(tmp, path) == 0 else { throw failed }
        } catch {
            unlink(tmp)
            throw failed
        }
        #if canImport(Darwin)
        // Not in backups. Not covered by the Linux tests.
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
    }
}
