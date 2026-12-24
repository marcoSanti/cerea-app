#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The sockets of the listener the browser is sent back to.
enum LoopbackSocket {
    struct Unavailable: Error, CustomStringConvertible {
        var description: String
    }

    static func readable(_ fd: Int32) -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, 100) > 0
    }

    /// To be called on a socket as soon as it exists, before anything is written to it. False when
    /// it could not be done (XNU refuses on a socket already reset): then nothing may be sent, as
    /// `send` would kill the process with SIGPIPE. Linux does it per `send` instead.
    static func withoutSIGPIPE(_ fd: Int32) -> Bool {
        #if canImport(Darwin)
        var one: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
        #else
        return true
        #endif
    }

    /// Sends a whole response; a peer that already hung up gives no signal. On Apple systems the
    /// socket must have passed `withoutSIGPIPE`.
    static func write(_ client: Int32, _ response: String) {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        let bytes = Array(response.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(client, $0.baseAddress! + sent, bytes.count - sent, flags) }
            if n <= 0 { return }
            sent += n
        }
    }

    /// A TCP socket bound to a free port of 127.0.0.1, and that port.
    static func open() throws -> (Int32, Int) {
        #if canImport(Darwin)
        let type = SOCK_STREAM
        #else
        let type = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { throw Unavailable(description: "no socket") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else { close(fd); throw Unavailable(description: "bad address") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Bool in
                bind(fd, raw, length) == 0 && getsockname(fd, raw, &length) == 0
            }
        }
        guard bound else { close(fd); throw Unavailable(description: "cannot bind") }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }
}
#endif
