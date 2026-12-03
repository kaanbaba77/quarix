import Foundation

/// Typo-tolerant matching: "invoise", "invioce", "pythn" still find invoice / python.
/// Uses Myers' bit-parallel approximate substring search (one pass over the name, 64 patterns bits) plus
/// adjacent-swap variants so a transposition counts as a single typo.
public struct ApproxPattern {
    public let bytes: [UInt8]
    let m: Int
    var peq = [UInt64](repeating: 0, count: 256)
    let swaps: [[UInt8]]
    /// Allowed typos for this token: none below 4 chars, 1 up to 8, 2 beyond.
    public let maxTypos: Int

    public init(_ p: [UInt8]) {
        bytes = p
        m = min(p.count, 64)
        for (i, c) in p.prefix(64).enumerated() { peq[Int(c)] |= (1 << UInt64(i)) }
        var sw: [[UInt8]] = []
        if p.count >= 4 {
            for i in 0..<(p.count - 1) where p[i] != p[i + 1] {
                var v = p; v.swapAt(i, i + 1); sw.append(v)
            }
        }
        swaps = sw
        maxTypos = p.count < 4 ? 0 : (p.count <= 8 ? 1 : 2)
    }

    /// Minimum edit distance between the pattern and any substring of `t` (Sellers / Myers 1999).
    @inline(__always)
    public func substringDistance(_ t: UnsafePointer<UInt8>, _ n: Int) -> Int {
        guard m > 0 else { return 0 }
        var pv: UInt64 = ~0, mv: UInt64 = 0
        var score = m, best = m
        let high: UInt64 = 1 << UInt64(m - 1)
        for j in 0..<n {
            let eq = peq[Int(t[j])]
            let xv = eq | mv
            let xh = (((eq & pv) &+ pv) ^ pv) | eq
            var ph = mv | ~(xh | pv)
            var mh = pv & xh
            if ph & high != 0 { score += 1 } else if mh & high != 0 { score -= 1 }
            ph <<= 1          // search mode: the top row stays 0 so a match may start anywhere
            mh <<= 1
            pv = mh | ~(xv | ph)
            mv = ph & xv
            if score < best { best = score; if best == 0 { break } }
        }
        return best
    }

    /// 0 = exact substring, 1…maxTypos = typos needed, nil = no match.
    @inline(__always)
    public func typos(in t: UnsafePointer<UInt8>, _ n: Int) -> Int? {
        if bytes.withUnsafeBufferPointer({ memmem(t, n, $0.baseAddress!, $0.count) }) != nil { return 0 }
        guard maxTypos > 0 else { return nil }
        for v in swaps where v.withUnsafeBufferPointer({ memmem(t, n, $0.baseAddress!, $0.count) }) != nil { return 1 }
        let d = substringDistance(t, n)
        return d <= maxTypos ? d : nil
    }

    public func typos(in s: [UInt8]) -> Int? {
        s.withUnsafeBufferPointer { b in b.count == 0 ? nil : typos(in: b.baseAddress!, b.count) }
    }
}
