#if !os(iOS)
import Foundation

/// The changed lines between two texts, with three lines around them, as `git diff` has them.
/// Myers' algorithm in linear space; past `costLimit` edits in one stretch it takes a good split
/// rather than the best one, so that two files with little in common cost no more.
enum LineDiff {
    static let context = 3
    static let costLimit = 1000

    static func hunks(old: String, new: String) -> (hunks: [AgentHunk], added: Int, removed: Int) {
        let a = lines(old), b = lines(new)
        let (oldChanged, newChanged) = changed(a, b)
        var ops: [AgentHunk.Line.Kind] = []
        ops.reserveCapacity(max(a.count, b.count))
        var i = 0, j = 0, added = 0, removed = 0
        while i < a.count || j < b.count {
            if i < a.count, oldChanged[i] {
                ops.append(.removed); i += 1; removed += 1
            } else if j < b.count, newChanged[j] {
                ops.append(.added); j += 1; added += 1
            } else {
                ops.append(.same); i += 1; j += 1
            }
        }
        return (group(ops, a, b), added, removed)
    }

    /// Without the newline that ends each; a last one does not make an empty line.
    private static func lines(_ text: String) -> [Substring.UTF8View] {
        var out = Substring(text).utf8.split(separator: 10, omittingEmptySubsequences: false)
        if out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    private static func text(_ line: Substring.UTF8View) -> String {
        String(decoding: line.last == 13 ? line.dropLast() : line, as: UTF8.self)
    }

    private static func group(_ ops: [AgentHunk.Line.Kind], _ a: [Substring.UTF8View], _ b: [Substring.UTF8View]) -> [AgentHunk] {
        // The stretches of `ops` to show.
        var shown: [Range<Int>] = []
        for (i, op) in ops.enumerated() where op != .same {
            let range = max(0, i - context)..<min(ops.count, i + context + 1)
            if let last = shown.last, range.lowerBound <= last.upperBound {
                shown[shown.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                shown.append(range)
            }
        }
        var hunks: [AgentHunk] = []
        var old = 0, new = 0, at = 0
        for range in shown {
            while at < range.lowerBound {
                if ops[at] != .added { old += 1 }
                if ops[at] != .removed { new += 1 }
                at += 1
            }
            var out: [AgentHunk.Line] = []
            out.reserveCapacity(range.count)
            while at < range.upperBound {
                switch ops[at] {
                case .same:
                    out.append(.init(kind: .same, old: old + 1, new: new + 1, text: text(a[old])))
                    old += 1; new += 1
                case .removed:
                    out.append(.init(kind: .removed, old: old + 1, new: nil, text: text(a[old])))
                    old += 1
                case .added:
                    out.append(.init(kind: .added, old: nil, new: new + 1, text: text(b[new])))
                    new += 1
                }
                at += 1
            }
            hunks.append(AgentHunk(lines: out))
        }
        return hunks
    }

    /// Which lines of each side are not in the other's place.
    private static func changed(_ a: [Substring.UTF8View], _ b: [Substring.UTF8View]) -> ([Bool], [Bool]) {
        // By their bytes: two strings Swift calls equal may still differ there.
        var ids: [[UInt8]: Int32] = [:]
        ids.reserveCapacity(a.count + b.count)
        func id(_ line: Substring.UTF8View) -> Int32 {
            let key = Array(line)
            if let found = ids[key] { return found }
            let next = Int32(ids.count)
            ids[key] = next
            return next
        }
        let x = a.map(id), y = b.map(id)
        var oldChanged = [Bool](repeating: false, count: x.count)
        var newChanged = [Bool](repeating: false, count: y.count)
        // A line the other side does not have at all is changed, whatever else: left out, the rest
        // is small even when much was rewritten.
        let inOld = Set(x), inNew = Set(y)
        var xs: [Int32] = [], ys: [Int32] = [], xAt: [Int] = [], yAt: [Int] = []
        for (i, line) in x.enumerated() {
            if inNew.contains(line) { xs.append(line); xAt.append(i) } else { oldChanged[i] = true }
        }
        for (j, line) in y.enumerated() {
            if inOld.contains(line) { ys.append(line); yAt.append(j) } else { newChanged[j] = true }
        }
        var search = Search(a: xs, b: ys)
        search.compare(0, xs.count, 0, ys.count)
        for (i, was) in search.aChanged.enumerated() where was { oldChanged[xAt[i]] = true }
        for (j, was) in search.bChanged.enumerated() where was { newChanged[yAt[j]] = true }
        return (oldChanged, newChanged)
    }

    private struct Search {
        let a: [Int32], b: [Int32]
        var aChanged: [Bool], bChanged: [Bool]
        /// The furthest `x` of each diagonal, forward and backward.
        private var forward: [Int], backward: [Int]
        private let offset: Int

        init(a: [Int32], b: [Int32]) {
            self.a = a; self.b = b
            aChanged = [Bool](repeating: false, count: a.count)
            bChanged = [Bool](repeating: false, count: b.count)
            offset = min(LineDiff.costLimit, (a.count + b.count) / 2 + 1) + 1
            forward = [Int](repeating: 0, count: 2 * offset + 1)
            backward = forward
        }

        mutating func compare(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) {
            var aLow = aStart, aHigh = aEnd, bLow = bStart, bHigh = bEnd
            while aLow < aHigh, bLow < bHigh, a[aLow] == b[bLow] { aLow += 1; bLow += 1 }
            while aLow < aHigh, bLow < bHigh, a[aHigh - 1] == b[bHigh - 1] { aHigh -= 1; bHigh -= 1 }
            if aLow == aHigh || bLow == bHigh { return mark(aLow, aHigh, bLow, bHigh) }
            let (x, y) = split(aLow, aHigh - aLow, bLow, bHigh - bLow)
            if (x == 0 && y == 0) || (x == aHigh - aLow && y == bHigh - bLow) { return mark(aLow, aHigh, bLow, bHigh) }
            compare(aLow, aLow + x, bLow, bLow + y)
            compare(aLow + x, aHigh, bLow + y, bHigh)
        }

        private mutating func mark(_ aLow: Int, _ aHigh: Int, _ bLow: Int, _ bHigh: Int) {
            for i in aLow..<aHigh { aChanged[i] = true }
            for j in bLow..<bHigh { bChanged[j] = true }
        }

        /// A point of a shortest edit path, from the middle.
        private mutating func split(_ aLow: Int, _ n: Int, _ bLow: Int, _ m: Int) -> (Int, Int) {
            let delta = n - m
            let odd = delta & 1 != 0
            forward[offset + 1] = 0
            backward[offset + 1] = 0
            let limit = min((n + m + 1) / 2, LineDiff.costLimit)
            var best = (x: 0, y: 0)
            for d in 0...limit {
                for k in stride(from: -d, through: d, by: 2) {
                    var x = k == -d || (k != d && forward[offset + k - 1] < forward[offset + k + 1])
                        ? forward[offset + k + 1] : forward[offset + k - 1] + 1
                    var y = x - k
                    while x < n, y < m, a[aLow + x] == b[bLow + y] { x += 1; y += 1 }
                    forward[offset + k] = x
                    if x <= n, y <= m, x + y > best.x + best.y { best = (x, y) }
                    let other = delta - k
                    if odd, abs(other) <= d - 1, x + backward[offset + other] >= n, x <= n, y <= m { return (x, y) }
                }
                for k in stride(from: -d, through: d, by: 2) {
                    var x = k == -d || (k != d && backward[offset + k - 1] < backward[offset + k + 1])
                        ? backward[offset + k + 1] : backward[offset + k - 1] + 1
                    var y = x - k
                    while x < n, y < m, a[aLow + n - 1 - x] == b[bLow + m - 1 - y] { x += 1; y += 1 }
                    backward[offset + k] = x
                    let other = delta - k
                    if !odd, abs(other) <= d, x + forward[offset + other] >= n, x <= n, y <= m { return (n - x, m - y) }
                }
            }
            return best
        }
    }
}
#endif
