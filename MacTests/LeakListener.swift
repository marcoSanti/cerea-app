import Foundation
import Darwin

/// Counts what reaches this computer: TCP connections (a preconnect sends nothing else) and UDP
/// datagrams (STUN). One per page, so nothing late is counted against the next.
final class LeakListener: @unchecked Sendable {
    struct Unavailable: Error, CustomStringConvertible { var description: String }

    let host: String
    private(set) var tcpPort = 0
    private(set) var udpPort = 0

    private let lock = NSLock()
    private var connectionCount = 0
    private var datagramCount = 0
    private var stopping = false
    private var tcp: Int32 = -1
    private var udp: Int32 = -1
    private let done = DispatchGroup()

    var connections: Int { locked { connectionCount } }
    var datagrams: Int { locked { datagramCount } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    init(host: String) throws {
        self.host = host
        (tcp, tcpPort) = try Self.open(host: host, stream: true)
        (udp, udpPort) = try Self.open(host: host, stream: false)
        guard listen(tcp, 32) == 0 else { throw Unavailable(description: "listen failed") }
        spawn { [self] in
            while !locked({ stopping }) {
                guard Self.readable(tcp) else { continue }
                let client = accept(tcp, nil, nil)
                if client < 0 { continue }
                locked { connectionCount += 1 }
                // Nothing may be sent without it: `send` would kill the process with SIGPIPE.
                guard Self.withoutSIGPIPE(client) else { close(client); continue }
                spawn { [self] in serve(client) }
            }
            close(tcp)
        }
        spawn { [self] in
            var buffer = [UInt8](repeating: 0, count: 2048)
            while !locked({ stopping }) {
                guard Self.readable(udp) else { continue }
                if recv(udp, &buffer, buffer.count, 0) >= 0 { locked { datagramCount += 1 } }
            }
            close(udp)
        }
    }

    deinit { locked { stopping = true } }

    func stop() {
        locked { stopping = true }
        _ = done.wait(timeout: .now() + 3)
    }

    private func spawn(_ body: @escaping @Sendable () -> Void) {
        done.enter()
        let group = done
        Thread { body(); group.leave() }.start()
    }

    static func readable(_ fd: Int32) -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, 100) > 0
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = [UInt8](repeating: 0, count: 8192)
        var p = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 1000) > 0 else { return }
        let n = recv(client, &buffer, buffer.count, 0)
        guard n > 0 else { return }
        let body = "<!doctype html><title>reached</title>ok"
        Self.write(client, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n\(body)")
    }

    private static func withoutSIGPIPE(_ fd: Int32) -> Bool {
        var one: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    private static func write(_ client: Int32, _ response: String) {
        let bytes = Array(response.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(client, $0.baseAddress! + sent, bytes.count - sent, 0) }
            if n <= 0 { return }
            sent += n
        }
    }

    static func open(host: String, stream: Bool) throws -> (Int32, Int) {
        let type = stream ? SOCK_STREAM : SOCK_DGRAM
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { throw Unavailable(description: "no socket") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { close(fd); throw Unavailable(description: "bad address") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Bool in
                bind(fd, raw, length) == 0 && getsockname(fd, raw, &length) == 0
            }
        }
        guard bound else { close(fd); throw Unavailable(description: "cannot bind") }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    /// This computer's first IPv4 address that is not loopback or link-local, if it has one. WebRTC
    /// does not use the loopback interface, so a STUN test needs one.
    static func externalAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  Int32(item.ifa_flags) & Int32(IFF_UP) != 0, Int32(item.ifa_flags) & Int32(IFF_LOOPBACK) == 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard inet_ntop(AF_INET, &ip, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let value = String(decoding: text.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !value.hasPrefix("169.254.") { found.append((String(cString: item.ifa_name), value)) }
        }
        return (found.first { $0.name.hasPrefix("en") || $0.name.hasPrefix("eth") } ?? found.first)?.address
    }
}
