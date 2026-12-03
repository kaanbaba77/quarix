import Foundation

/// Case + diacritic folding so "muller" matches "Müller", "resume" matches "Résumé", "ISTANBUL" matches "İstanbul".
public enum Fold {
    @inline(__always)
    public static func fold(_ bytes: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        var ascii = true
        for b in bytes where b >= 0x80 { ascii = false; break }
        if ascii {
            for b in bytes { out.append((b >= 0x41 && b <= 0x5A) ? b | 0x20 : b) }
            return
        }
        let s = String(decoding: bytes, as: UTF8.self)
        out.append(contentsOf: foldString(s).utf8)
    }

    public static func foldString(_ s: String) -> String {
        var r = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        if r.contains("ı") { r = r.replacingOccurrences(of: "ı", with: "i") }
        if r.contains("ß") { r = r.replacingOccurrences(of: "ß", with: "ss") }
        return r.precomposedStringWithCanonicalMapping
    }

    public static func foldBytes(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var tmp = Array(s.utf8)
        tmp.withUnsafeBufferPointer { fold($0, into: &out) }
        return out
    }
}
