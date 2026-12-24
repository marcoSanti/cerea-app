import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(Security)
import Security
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

protocol KeychainStorage: Sendable {
    func read(service: String, account: String) throws -> Data?
    func write(_ data: Data?, service: String, account: String) throws
}

#if canImport(Security)
private struct SystemKeychain: KeychainStorage {
    func read(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SignInError.storage("the keychain could not be read (\(status))")
        }
        return result as? Data
    }

    func write(_ data: Data?, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SignInError.storage("the keychain entry could not be removed (\(status))")
            }
            return
        }
        let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw SignInError.storage("the keychain could not be updated (\(updateStatus))")
        }
        var add = query
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SignInError.storage("the keychain could not be written (\(addStatus))")
        }
    }
}
#endif

/// The tokens of every server. On Apple platforms, when initialised with a `keychainService`,
/// tokens are kept in the system Keychain rather than in a plaintext file on disk. Otherwise
/// (on Linux, for non-secret certificate pins, and in isolated test directories) they are kept in
/// a 0600 file inside a 0700 directory.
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
    private let keychainService: String?
    private let keychain: (any KeychainStorage)?
    private var path: String { directory + "/" + file }

    /// Stable key identifying this backing store in `SignInSession.shared`.
    var identity: String {
        let dir = PrivateDirectory.resolve(directory)
        return keychainService.map { "keychain:\($0)\n\(dir)" } ?? dir
    }

    /// File-backed store in `directory` (made private 0700).
    public init(directory: String) {
        self.directory = directory
        file = "tokens.json"
        keychainService = nil
        keychain = nil
    }

    /// Keychain-backed store for tokens on Apple platforms (falls back to file-backed on Linux).
    /// `directory` is still used for non-secret companion data such as certificate pins and
    /// one-time migration of any legacy plaintext `tokens.json`.
    public init(directory: String, keychainService: String) {
        self.directory = directory
        file = "tokens.json"
        #if canImport(Security)
        self.keychainService = keychainService
        self.keychain = SystemKeychain()
        #else
        self.keychainService = nil
        self.keychain = nil
        #endif
    }

    /// Injectable Keychain backend for tests (runs on both Linux and macOS).
    init(directory: String, keychainService: String, keychain: any KeychainStorage) {
        self.directory = directory
        file = "tokens.json"
        self.keychainService = keychainService
        self.keychain = keychain
    }

    /// Another file kept the same way (e.g. `certificates.json`).
    init(directory: String, file: String) {
        self.directory = directory
        self.file = file
        keychainService = nil
        keychain = nil
    }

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
        if let service = keychainService, let keychain {
            if let data = try keychain.read(service: service, account: file) {
                return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
            // One-time migration from an older plaintext tokens file if present.
            if let legacy = migrateLegacyFile(service: service, keychain: keychain) {
                return legacy
            }
            return [:]
        }
        return try readFile()
    }

    private func migrateLegacyFile(service: String, keychain: any KeychainStorage) -> [String: Any]? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              let data = try? handle.readToEnd(),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !all.isEmpty else {
            return nil
        }
        if (try? keychain.write(data, service: service, account: file)) != nil {
            unlink(path)
        }
        return all
    }

    private func readFile() throws -> [String: Any] {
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

    /// Written whole; into Keychain when enabled, otherwise beside the file and renamed over it.
    private func write(_ all: [String: Any]) throws {
        if let service = keychainService, let keychain {
            if all.isEmpty {
                try keychain.write(nil, service: service, account: file)
            } else {
                let data: Data
                do { data = try JSONSerialization.data(withJSONObject: all) }
                catch { throw SignInError.storage("the tokens could not be encoded") }
                try keychain.write(data, service: service, account: file)
            }
            return
        }
        try writeFile(all)
    }

    private func writeFile(_ all: [String: Any]) throws {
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
