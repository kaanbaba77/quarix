import Foundation

/// Structured constraints parsed from a query like `report ext:pdf in:~/Desktop modified:week size:>1mb`.
public struct SearchFilter {
    public var exts: [[UInt8]] = []          // folded extensions without the dot
    public var onlyDirs = false
    public var onlyFiles = false
    public var minMtime: UInt32 = 0
    public var maxMtime: UInt32 = .max
    public var minKB: UInt32 = 0
    public var maxKB: UInt32 = .max
    public var scope: String?                 // absolute folder path
    public var pathContains: [[UInt8]] = []   // folded fragments some ancestor folder name must contain
    public init() {}

    public var isEmpty: Bool {
        exts.isEmpty && !onlyDirs && !onlyFiles && minMtime == 0 && maxMtime == .max && minKB == 0 && maxKB == .max
            && pathContains.isEmpty && scope == nil
    }

    /// Hot-path check against an index entry (scope is handled by the caller).
    @inline(__always)
    func matches(_ e: IEntry, _ F: UnsafeBufferPointer<UInt8>, _ E: UnsafeBufferPointer<IEntry>) -> Bool {
        let isDir = e.flags & EFlag.dir != 0 && e.flags & EFlag.package == 0
        if onlyDirs && !isDir { return false }
        if onlyFiles && isDir { return false }
        if e.mtime < minMtime || e.mtime > maxMtime { return false }
        if minKB > 0 || maxKB != .max {
            if isDir || e.sizeKB < minKB || e.sizeKB > maxKB { return false }
        }
        if !exts.isEmpty {
            let s = Int(e.foldOff), l = Int(e.foldLen)
            var dot = -1
            var i = s + l - 1
            while i > s { if F[i] == 0x2E { dot = i; break }; i -= 1 }
            if dot < 0 { return false }
            let elen = s + l - dot - 1
            var ok = false
            for x in exts where x.count == elen {
                var same = true
                for k in 0..<elen where F[dot + 1 + k] != x[k] { same = false; break }
                if same { ok = true; break }
            }
            if !ok { return false }
        }
        if !pathContains.isEmpty {
            for frag in pathContains {
                var j = Int(e.parent), found = false
                while j >= 0 {
                    let a = E[j]
                    if a.flags & EFlag.root != 0 { break }
                    if Int(a.foldLen) >= frag.count {
                        let hit = frag.withUnsafeBufferPointer { memmem(F.baseAddress! + Int(a.foldOff), Int(a.foldLen), $0.baseAddress!, $0.count) }
                        if hit != nil { found = true; break }
                    }
                    j = Int(a.parent)
                }
                if !found { return false }
            }
        }
        return true
    }
}

public struct ParsedQuery {
    public var text: String
    /// Phrase to look for *inside* files: a leading "quoted phrase" or content:… / text:…
    public var content: String?
    public var filter: SearchFilter
    public var chips: [String]       // human-readable summary of the filters
    public var hasFilters: Bool { !filter.isEmpty }
}

public enum QueryParser {
    public static let kinds: [String: [String]] = [
        "image": ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "svg", "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "ico", "avif"],
        "video": ["mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "prproj"],
        "audio": ["mp3", "wav", "m4a", "flac", "aac", "ogg", "aiff", "aif", "opus", "wma"],
        "doc": ["pdf", "doc", "docx", "pages", "txt", "md", "rtf", "odt", "tex", "epub"],
        "sheet": ["xls", "xlsx", "csv", "numbers", "tsv", "ods", "parquet"],
        "slides": ["ppt", "pptx", "key", "odp"],
        "code": ["swift", "py", "js", "ts", "tsx", "jsx", "c", "cc", "cpp", "h", "hpp", "m", "mm", "rs", "go", "java", "kt", "rb",
                 "php", "sh", "zsh", "json", "yaml", "yml", "toml", "html", "css", "scss", "sql", "ipynb", "lua", "cs", "r", "gd"],
        "archive": ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg"],
        "app": ["app"],
    ]
    static let kindAliases: [String: String] = [
        "images": "image", "img": "image", "photo": "image", "photos": "image", "pic": "image", "pics": "image",
        "videos": "video", "movie": "video", "movies": "video", "music": "audio", "sound": "audio",
        "docs": "doc", "document": "doc", "documents": "doc", "pdfs": "doc", "spreadsheet": "sheet", "excel": "sheet",
        "presentation": "slides", "deck": "slides", "source": "code", "zip": "archive", "archives": "archive",
        "apps": "app", "application": "app", "applications": "app",
    ]

    /// Splits on spaces but keeps `"quoted strings"` (and `key:"quoted value"`) together.
    static func tokenize(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inQ = false
        for ch in s {
            if ch == "\"" { inQ.toggle(); continue }
            if ch == " " && !inQ { if !cur.isEmpty { out.append(cur); cur = "" } } else { cur.append(ch) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    public static func parse(_ q: String, home: String = NSHomeDirectory(), now: Date = Date()) -> ParsedQuery {
        var content: String?
        var q = q
        // leading "quoted phrase" (closing quote optional while typing) → search inside files
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") {
            let body = trimmed.dropFirst()
            if let close = body.firstIndex(of: "\"") {
                content = String(body[..<close]); q = String(body[body.index(after: close)...])
            } else { content = String(body); q = "" }
        }
        var f = SearchFilter()
        var text: [String] = []
        var chips: [String] = []
        let cal = Calendar.current
        for tok in tokenize(q) {
            guard let colon = tok.firstIndex(of: ":"), colon != tok.startIndex else { text.append(tok); continue }
            let key = tok[..<colon].lowercased()
            let val = String(tok[tok.index(after: colon)...])
            if val.isEmpty { if ["ext", "kind", "in", "modified", "size", "type", "date"].contains(key) { continue }; text.append(tok); continue }
            switch key {
            case "ext", "extension":
                let list = val.lowercased().split(separator: ",").map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }
                f.exts += list.map { Array($0.utf8) }
                chips.append("." + list.joined(separator: " ."))
            case "kind", "type", "is":
                let v = kindAliases[val.lowercased()] ?? val.lowercased()
                if v == "folder" || v == "folders" || v == "dir" { f.onlyDirs = true; chips.append("folders") }
                else if v == "file" || v == "files" { f.onlyFiles = true; chips.append("files") }
                else if let exts = kinds[v] { f.exts += exts.map { Array($0.utf8) }; chips.append(v) }
                else { f.exts.append(Array(v.utf8)); chips.append("." + v) }
            case "in", "under", "path":
                let expanded = (val as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                if expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                    f.scope = expanded; chips.append("in " + abbreviate(expanded, home))
                } else if FileManager.default.fileExists(atPath: home + "/" + val, isDirectory: &isDir), isDir.boolValue {
                    f.scope = home + "/" + val; chips.append("in ~/" + val)
                } else {
                    f.pathContains.append(Fold.foldBytes(val)); chips.append("in …\(val)…")
                }
            case "modified", "date", "mod", "changed", "after", "before":
                if let (lo, hi, label) = dateRange(val.lowercased(), key: key, now: now, cal: cal) {
                    f.minMtime = max(f.minMtime, lo); f.maxMtime = min(f.maxMtime, hi); chips.append(label)
                } else { text.append(tok) }
            case "content", "text", "contains", "inside":
                content = (content.map { $0 + " " } ?? "") + val
            case "size":
                if let (lo, hi, label) = sizeRange(val.lowercased()) {
                    f.minKB = max(f.minKB, lo); f.maxKB = min(f.maxKB, hi); chips.append(label)
                } else { text.append(tok) }
            default:
                text.append(tok)
            }
        }
        if let c = content?.trimmingCharacters(in: .whitespaces), !c.isEmpty { content = c; chips.insert("inside files", at: 0) } else { content = nil }
        return ParsedQuery(text: text.joined(separator: " "), content: content, filter: f, chips: chips)
    }

    static func abbreviate(_ p: String, _ home: String) -> String { p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p }

    static func dateRange(_ v: String, key: String, now: Date, cal: Calendar) -> (UInt32, UInt32, String)? {
        let t = UInt32(clamping: Int(now.timeIntervalSince1970))
        let midnight = UInt32(clamping: Int(cal.startOfDay(for: now).timeIntervalSince1970))
        func since(_ s: UInt32, _ label: String) -> (UInt32, UInt32, String) { (s, .max, label) }
        if key == "after" || key == "before" {
            let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
            guard let d = fmt.date(from: v) else { return nil }
            let x = UInt32(clamping: Int(d.timeIntervalSince1970))
            return key == "after" ? (x, .max, "after \(v)") : (0, x, "before \(v)")
        }
        switch v {
        case "today": return since(midnight, "today")
        case "yesterday": return (midnight &- 86_400, midnight, "yesterday")
        case "week", "thisweek": return since(t &- 7 * 86_400, "past week")
        case "month", "thismonth": return since(t &- 30 * 86_400, "past month")
        case "year", "thisyear": return since(t &- 365 * 86_400, "past year")
        default: break
        }
        // <3d, >2w, 12h, 6m(onths), 1y
        var s = Substring(v)
        var older = false
        if s.hasPrefix("<") { s = s.dropFirst() } else if s.hasPrefix(">") { older = true; s = s.dropFirst() }
        guard let unit = s.last, let n = Double(s.dropLast()) else { return nil }
        let secs: Double
        switch unit {
        case "h": secs = 3600; case "d": secs = 86_400; case "w": secs = 7 * 86_400
        case "m": secs = 30 * 86_400; case "y": secs = 365 * 86_400
        default: return nil
        }
        let edge = UInt32(clamping: Int(Double(t) - n * secs))
        return older ? (0, edge, "older than \(s)") : (edge, .max, "within \(s)")
    }

    static func sizeRange(_ v: String) -> (UInt32, UInt32, String)? {
        var s = Substring(v)
        var mode = ">"
        if s.hasPrefix(">") || s.hasPrefix("<") { mode = String(s.first!); s = s.dropFirst() }
        var mult = 1.0 / 1024   // bytes -> KB
        let lower = s.lowercased()
        let units: [(String, Double)] = [("kb", 1), ("mb", 1024), ("gb", 1_048_576), ("tb", 1_073_741_824),
                                         ("k", 1), ("m", 1024), ("g", 1_048_576), ("b", 0.0009765625)]
        for (suf, m) in units where lower.hasSuffix(suf) {
            mult = m; s = s.dropLast(suf.count); break
        }
        guard let n = Double(s) else { return nil }
        let kbv = UInt32(clamping: Int(n * mult))
        return mode == "<" ? (0, kbv, "< \(v.dropFirst())") : (kbv, .max, "> \(v.hasPrefix(">") ? String(v.dropFirst()) : v)")
    }
}
