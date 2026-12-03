import Foundation

/// Batch rename (PowerRename-style): compute new names from a rule, validate them, and apply them safely
/// (swaps like a→b, b→a work, case-only renames work, nothing outside the selection is ever overwritten).
public struct RenameItem {
    public let path: String
    public let isDir: Bool
    public let mtime: Int
    public init(path: String, isDir: Bool, mtime: Int) { self.path = path; self.isDir = isDir; self.mtime = mtime }
    public var name: String { (path as NSString).lastPathComponent }
    public var parent: String { (path as NSString).deletingLastPathComponent }
}

public struct RenameRule {
    public enum Mode: Int { case replace, pattern, affix, changeCase }
    public enum Case: Int { case lower, upper, title, sentence }
    public var mode: Mode = .replace
    // replace
    public var find = "", replacement = ""
    public var regex = false, matchCase = false
    /// Apply to the extension too (replace / change case). Otherwise only the part before the extension changes.
    public var includeExtension = false
    // pattern: "#" runs become numbers ("###" → 001), {name} the current name, {date} the modified date, {folder} the parent folder
    public var pattern = "{name}"
    public var start = 1, step = 1
    // affix
    public var prefix = "", suffix = ""
    // case
    public var caseStyle: Case = .lower
    public init() {}
}

public enum BatchRename {
    /// Name → (stem, ext). Folders and dot-files (".zshrc") have no extension.
    public static func split(_ name: String, isDir: Bool) -> (stem: String, ext: String) {
        guard !isDir, let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }

    private static func join(_ stem: String, _ ext: String) -> String { ext.isEmpty ? stem : stem + "." + ext }

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    /// New names for `items`, in order. Returns a regex error message if the pattern doesn't compile.
    public static func newNames(_ rule: RenameRule, for items: [RenameItem]) -> (names: [String], error: String?) {
        var re: NSRegularExpression?
        if rule.mode == .replace && rule.regex && !rule.find.isEmpty {
            do { re = try NSRegularExpression(pattern: rule.find, options: rule.matchCase ? [] : [.caseInsensitive]) }
            catch { return (items.map(\.name), "Invalid regular expression") }
        }
        var out: [String] = []
        out.reserveCapacity(items.count)
        for (i, it) in items.enumerated() {
            let name = it.name
            let (stem, ext) = split(name, isDir: it.isDir)
            switch rule.mode {
            case .replace:
                guard !rule.find.isEmpty else { out.append(name); continue }
                let target = rule.includeExtension ? name : stem
                let replaced: String
                if let re {
                    let ns = target as NSString
                    replaced = re.stringByReplacingMatches(in: target, range: NSRange(location: 0, length: ns.length), withTemplate: rule.replacement)
                } else {
                    replaced = target.replacingOccurrences(of: rule.find, with: rule.replacement, options: rule.matchCase ? [.literal] : [.caseInsensitive, .literal])
                }
                out.append(rule.includeExtension ? replaced : join(replaced, ext))
            case .pattern:
                out.append(join(expand(rule.pattern, stem: stem, item: it, number: rule.start + i * rule.step), ext))
            case .affix:
                out.append(join(rule.prefix + stem + rule.suffix, ext))
            case .changeCase:
                let target = rule.includeExtension ? name : stem
                let c = applyCase(target, rule.caseStyle)
                out.append(rule.includeExtension ? c : join(c, ext))
            }
        }
        return (out, nil)
    }

    private static func expand(_ p: String, stem: String, item: RenameItem, number: Int) -> String {
        var out = ""
        var i = p.startIndex
        while i < p.endIndex {
            let c = p[i]
            if c == "#" {
                var j = i; var n = 0
                while j < p.endIndex && p[j] == "#" { n += 1; j = p.index(after: j) }
                let s = String(abs(number))
                out += (number < 0 ? "-" : "") + String(repeating: "0", count: max(0, n - s.count)) + s
                i = j; continue
            }
            if c == "{", let close = p[i...].firstIndex(of: "}") {
                let token = p[p.index(after: i)..<close].lowercased()
                let value: String?
                switch token {
                case "name": value = stem
                case "date": value = dateFmt.string(from: Date(timeIntervalSince1970: TimeInterval(item.mtime)))
                case "folder", "parent": value = (item.parent as NSString).lastPathComponent
                case "n": value = String(number)
                default: value = nil
                }
                if let value { out += value; i = p.index(after: close); continue }
            }
            out.append(c)
            i = p.index(after: i)
        }
        return out
    }

    private static func applyCase(_ s: String, _ c: RenameRule.Case) -> String {
        switch c {
        case .lower: return s.lowercased()
        case .upper: return s.uppercased()
        case .title: return s.capitalized
        case .sentence:
            let l = s.lowercased()
            guard let f = l.firstIndex(where: { $0.isLetter }) else { return l }
            return l.replacingCharacters(in: f...f, with: l[f...f].uppercased())
        }
    }

    /// One problem message per item (nil = fine). `exists` checks whether a path is taken on disk.
    public static func validate(_ items: [RenameItem], _ names: [String], exists: (String) -> Bool) -> [String?] {
        let sources = Set(items.map { $0.path.lowercased() })
        var targets: [String: Int] = [:]
        for (it, n) in zip(items, names) { targets[(it.parent + "/" + n).lowercased(), default: 0] += 1 }
        return zip(items, names).map { it, n -> String? in
            if n == it.name { return nil }
            if n.trimmingCharacters(in: .whitespaces).isEmpty || n == "." || n == ".." { return "Empty name" }
            if n.contains("/") { return "Names can't contain “/”" }
            if n.contains(":") { return "Names can't contain “:”" }
            if n.utf8.count > 255 { return "Name too long" }
            let t = (it.parent + "/" + n).lowercased()
            if (targets[t] ?? 0) > 1 { return "Duplicate name" }
            if !sources.contains(t) && exists(it.parent + "/" + n) { return "Already exists" }
            return nil
        }
    }

    /// Renames `moves` (from → to). Uses temporary names when targets collide with other sources (swaps),
    /// never overwrites anything else, and rolls back on failure. Returns the moves actually applied.
    public static func perform(_ moves: [(from: String, to: String)]) -> (done: [(from: String, to: String)], error: String?) {
        let changed = moves.filter { $0.from != $0.to }
        guard !changed.isEmpty else { return ([], nil) }
        let sources = Set(changed.map { $0.from.lowercased() })
        let needTemp = changed.contains { $0.to.lowercased() != $0.from.lowercased() && sources.contains($0.to.lowercased()) }
        var log: [(String, String)] = []         // every rename(2) we did, for rollback
        func mv(_ a: String, _ b: String) -> String? {
            let caseOnly = a.lowercased() == b.lowercased()
            let r = caseOnly ? rename(a, b) : renamex_np(a, b, UInt32(RENAME_EXCL))
            if r != 0 { return "“\((a as NSString).lastPathComponent)” → “\((b as NSString).lastPathComponent)”: " + String(cString: strerror(errno)) }
            log.append((a, b))
            return nil
        }
        func rollback() { for (a, b) in log.reversed() { _ = rename(b, a) } }
        if needTemp {
            let tag = UUID().uuidString.prefix(8)
            var temps: [String] = []
            for (i, m) in changed.enumerated() {
                let t = (m.from as NSString).deletingLastPathComponent + "/.msrename-\(tag)-\(i)"
                if let e = mv(m.from, t) { rollback(); return ([], e) }
                temps.append(t)
            }
            for (i, m) in changed.enumerated() {
                if let e = mv(temps[i], m.to) { rollback(); return ([], e) }
            }
        } else {
            for m in changed { if let e = mv(m.from, m.to) { rollback(); return ([], e) } }
        }
        return (changed, nil)
    }
}
