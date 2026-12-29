import Foundation

/// galopin allows one `run` per pairing; the second one names the first in its refusal, when it
/// can read its PID.
public enum LockHolder {
    private static let refusal = "another galopin is already running with this pairing"

    public static func refused(line: String) -> Bool { line.lowercased().contains(refusal) }

    public static func pid(fromLine line: String) -> Int32? {
        let marker = refusal + " (pid "
        let lower = line.lowercased()
        guard let range = lower.range(of: marker) else { return nil }
        let digits = lower[range.upperBound...].prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, lower[digits.endIndex...].hasPrefix(")") else { return nil }
        return Int32(digits)
    }
}

/// Other galopin copies of this user: parsing of `ps`, port of Cerea's galopinScan.ts.
public enum ProcessScan {
    public struct Row: Equatable, Sendable {
        public var pid: Int32
        public var ppid: Int32
        public var uid: UInt32
        /// `ps` lstart (C locale), nil when it could not be read.
        public var started: String?
        public var command: String
    }

    /// What `ps` is run with, so that lstart is the same text on every machine.
    public static let psArguments = ["-axo", "pid=,ppid=,uid=,lstart=,command="]

    public static func parse(_ text: String) -> [Row] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count >= 4, let pid = Int32(words[0]), let ppid = Int32(words[1]), let uid = UInt32(words[2]) else { return nil }
            // lstart is five words (`Sun Nov 29 10:00:00 2026`); the command is the rest, spaces kept.
            guard words.count >= 9 else { return nil }
            let start = words[3..<8]
            let readable = start.dropFirst(3).first?.contains(":") == true && Int(start.last!) != nil
            let command = String(line[words[8].startIndex...]).trimmingCharacters(in: .whitespaces)
            return Row(pid: pid, ppid: ppid, uid: uid, started: readable ? start.joined(separator: " ") : nil, command: command)
        }
    }

    /// Whether a command line is galopin running `run` or `serve`.
    public static func isGalopinRun(_ command: String) -> Bool {
        var search = command.startIndex..<command.endIndex
        while let found = command.range(of: "galopin", range: search) {
            search = found.upperBound..<command.endIndex
            let before = found.lowerBound == command.startIndex ? nil : command[command.index(before: found.lowerBound)]
            if let before, before != "/" && !before.isWhitespace { continue }
            if found.upperBound < command.endIndex, !command[found.upperBound].isWhitespace { continue }
            var words = command[found.upperBound...].split(whereSeparator: \.isWhitespace).map(String.init)
            while let w = words.first, w.hasPrefix("-") {
                words.removeFirst()
                if w == "--creds", !words.isEmpty { words.removeFirst() }
            }
            return words.first == "run" || words.first == "serve"
        }
        return false
    }

    /// galopin `run`/`serve` processes of this user, except `excluded` and what they started.
    public static func otherGalopins(_ rows: [Row], excluding excluded: [Int32], uid: UInt32) -> [Row] {
        var skip = Set<Int32>()
        var queue = excluded
        while let pid = queue.popLast() {
            if !skip.insert(pid).inserted { continue }
            queue += rows.filter { $0.ppid == pid }.map(\.pid)
        }
        return rows.filter { $0.uid == uid && !skip.contains($0.pid) && isGalopinRun($0.command) }
    }

    /// Re-checked right before a signal: a PID can be reused by another process.
    public static func isStillTheSame(_ rows: [Row], _ target: Row, uid: UInt32) -> Bool {
        rows.contains {
            $0.pid == target.pid && $0.uid == uid && $0.command == target.command
                && ($0.started == nil || target.started == nil || $0.started == target.started)
                && isGalopinRun($0.command)
        }
    }
}
