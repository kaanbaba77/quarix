import Foundation

/// Fuzzy scorer for short lists (apps, commands, recents). Higher is better; nil = no match.
public enum Fuzzy {
    public static func score(query q: [UInt8], target t: [UInt8]) -> Int? {
        if q.isEmpty { return 0 }
        if t.count >= q.count && Array(t.prefix(q.count)) == q {
            return t.count == q.count ? 1000 : 900 - (t.count - q.count)
        }
        // word starts
        var starts: [Int] = [0]
        for i in 1..<max(1, t.count) {
            let p = t[i - 1], c = t[i]
            if p == 0x20 || p == 0x2D || p == 0x5F || p == 0x2E || p == 0x2F { starts.append(i) }
            else if isUpperish(c) && !isUpperish(p) { starts.append(i) }
        }
        for s in starts.dropFirst() where t.count - s >= q.count && Array(t[s..<s + q.count]) == q {
            return 750 - s
        }
        // initials ("vsc" -> Visual Studio Code)
        if q.count >= 2 && q.count <= starts.count {
            var qi = 0
            for s in starts where qi < q.count && t[s] == q[qi] { qi += 1 }
            if qi == q.count { return 700 - starts.count }
        }
        // substring
        if q.count <= t.count {
            for i in 0...(t.count - q.count) where t[i] == q[0] && Array(t[i..<i + q.count]) == q { return 500 - i }
        }
        // subsequence with gap penalty
        var qi = 0, last = -1, gaps = 0
        for (i, c) in t.enumerated() where qi < q.count && c == q[qi] {
            if last >= 0 { gaps += i - last - 1 }
            last = i; qi += 1
        }
        if qi == q.count && q.count >= 2 { return max(1, 300 - gaps * 10 - t.count) }
        return nil
    }

    @inline(__always) private static func isUpperish(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
}
