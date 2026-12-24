import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The directory of the token and certificate files.
enum PrivateDirectory {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case notPrivate(String)

        var description: String {
            switch self {
            case .notPrivate(let why): return "The directory is not private: \(why)."
            }
        }
    }

    /// A directory only this user can use (0700). A symlink, another user's directory or a file is refused.
    static func ensure(_ path: String) throws {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil { throw Failure.notPrivate("it is a symbolic link") }
        var isDirectory: ObjCBool = false
        if !fm.fileExists(atPath: path, isDirectory: &isDirectory) {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else if !isDirectory.boolValue {
            throw Failure.notPrivate("it is a file")
        }
        let attributes = try fm.attributesOfItem(atPath: path)
        if let owner = attributes[.ownerAccountID] as? NSNumber, owner.uint32Value != getuid() {
            throw Failure.notPrivate("another user owns it")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    /// The path with symbolic links resolved, also when its end does not exist yet.
    static func resolve(_ path: String) -> String {
        var head = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        while head != "/", !FileManager.default.fileExists(atPath: head) {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        head = URL(fileURLWithPath: head).resolvingSymlinksInPath().path
        return tail.reduce(head) { ($0 as NSString).appendingPathComponent($1) }
    }
}
