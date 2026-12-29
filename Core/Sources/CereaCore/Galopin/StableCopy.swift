import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// galopin (and Node) run from a copy the app keeps in its own data directory, never from where the
/// app happens to be: galopin records its own path in what it writes (`os.Executable()`), and an
/// app can be moved, replaced or run from a translocated, read-only mount. The copy is checked
/// against the hash of the bundled file and made again when they differ.
/// Port of Cerea's desktop/src/main/stableGalopin.ts and nodeRuntime.ts.
public enum StableCopy {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notPrivateDirectory(String)
        case mismatch(String)
        case missing(String)

        public var description: String {
            switch self {
            case .notPrivateDirectory(let why): return "The directory for galopin is not private: \(why)."
            case .mismatch(let what): return "The copy of \(what) did not match the one built into the app."
            case .missing(let what): return "\(what) is not built into this app."
            }
        }
    }

    /// The marker galopin looks for beside itself: it then reports its upgrades as the app's, so
    /// Cerea never offers an install command that would put a second galopin beside this one.
    public static let desktopAppMarker = ".cerea-desktop-app"

    /// A directory only this user can use (0700). A symlink, another user's directory or a file is refused.
    public static func ensurePrivateDirectory(_ path: String) throws {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil { throw Failure.notPrivateDirectory("it is a symbolic link") }
        var isDirectory: ObjCBool = false
        if !fm.fileExists(atPath: path, isDirectory: &isDirectory) {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else if !isDirectory.boolValue {
            throw Failure.notPrivateDirectory("it is a file")
        }
        let attributes = try fm.attributesOfItem(atPath: path)
        if let owner = attributes[.ownerAccountID] as? NSNumber, owner.uint32Value != getuid() {
            throw Failure.notPrivateDirectory("another user owns it")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    /// The path of the copy of `bundled` in `<supportDirectory>/bin`, made (or made again) so that
    /// its hash is the bundled one.
    public static func ensureGalopin(bundled: String, supportDirectory: String) throws -> String {
        guard FileManager.default.fileExists(atPath: bundled) else { throw Failure.missing("galopin") }
        let fm = FileManager.default
        try ensurePrivateDirectory(supportDirectory)
        let dir = supportDirectory + "/bin"
        try ensurePrivateDirectory(dir)
        let target = dir + "/galopin"
        // Temporary copies a crash left behind.
        for name in try fm.contentsOfDirectory(atPath: dir) where name.hasPrefix(".galopin-") {
            try? fm.removeItem(atPath: dir + "/" + name)
        }
        // Read and written as bytes, so no extended attribute (quarantine) travels with the copy.
        let data = try Data(contentsOf: URL(fileURLWithPath: bundled))
        let want = Digest256.hex(of: data)
        let have = isSymlink(target) ? nil : try? Digest256.hex(ofFile: target)
        if have != want {
            // Written beside it and moved into place, so a running galopin keeps its file and
            // nothing ever sees half of one.
            let tmp = dir + "/.galopin-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
            try data.write(to: URL(fileURLWithPath: tmp))
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmp)
            guard try Digest256.hex(ofFile: tmp) == want else {
                try? fm.removeItem(atPath: tmp)
                throw Failure.mismatch("galopin")
            }
            guard rename(tmp, target) == 0 else {
                try? fm.removeItem(atPath: tmp)
                throw Failure.mismatch("galopin")
            }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target)
        let marker = dir + "/" + desktopAppMarker
        try Data("This galopin comes with a Cerea app; install a new app build instead.\n".utf8)
            .write(to: URL(fileURLWithPath: marker))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker)
        return target
    }

    public struct Node: Equatable, Sendable {
        /// The directory to put first on PATH (holds `node`, `npm` and `npx`).
        public var binDirectory: String
        public var version: String
    }

    /// The app's own Node, copied to `<supportDirectory>/node/<version>`. `bundled` is the unpacked
    /// Node tree with a `.node-sha256` file (hash of bin/node, then the version) that the build wrote.
    public static func ensureNode(bundled: String, supportDirectory: String) throws -> Node {
        let fm = FileManager.default
        guard let record = try? String(contentsOfFile: bundled + "/.node-sha256", encoding: .utf8) else { throw Failure.missing("Node") }
        let lines = record.split(separator: "\n").map(String.init)
        // The version becomes a directory name, so nothing but digits and dots.
        guard lines.count >= 2, lines[1].allSatisfy({ $0.isNumber || $0 == "." }), lines[1].first?.isNumber == true else {
            throw Failure.missing("Node")
        }
        let (hash, version) = (lines[0], lines[1])
        try ensurePrivateDirectory(supportDirectory)
        try ensurePrivateDirectory(supportDirectory + "/node")
        let target = supportDirectory + "/node/" + version
        let stamp = target + "/.installed-from"
        func matches() -> Bool {
            fm.fileExists(atPath: stamp) && (try? Digest256.hex(ofFile: target + "/bin/node")) == hash
        }
        if !matches() {
            try? fm.removeItem(atPath: target)
            try copyTree(bundled, to: target)
            try Data((version + "\n").utf8).write(to: URL(fileURLWithPath: stamp))
            guard matches() else { throw Failure.mismatch("Node") }
        }
        return Node(binDirectory: target + "/bin", version: version)
    }

    static func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    /// Copies bytes and permissions only. Symlinks stay symlinks (bin/npx points into lib/node_modules).
    static func copyTree(_ source: String, to target: String) throws {
        let fm = FileManager.default
        if let link = try? fm.destinationOfSymbolicLink(atPath: source) {
            try fm.createSymbolicLink(atPath: target, withDestinationPath: link)
            return
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source, isDirectory: &isDirectory) else { throw Failure.missing("Node") }
        if isDirectory.boolValue {
            try fm.createDirectory(atPath: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in try fm.contentsOfDirectory(atPath: source) {
                try copyTree(source + "/" + name, to: target + "/" + name)
            }
        } else {
            let data = try Data(contentsOf: URL(fileURLWithPath: source))
            try data.write(to: URL(fileURLWithPath: target))
            let mode = (try fm.attributesOfItem(atPath: source)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
            try fm.setAttributes([.posixPermissions: (mode & 0o100) != 0 ? 0o700 : 0o600], ofItemAtPath: target)
        }
    }
}
