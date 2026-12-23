import Darwin
import Foundation

public struct ContentHit {
    public let path: String
    public let mtime: Int
    public let line: Int?          // 1-based, text files only
    public let snippet: String?    // the matching line, trimmed around the match
    public let fromSpotlight: Bool
}

/// "Search inside files": a parallel scan of text/code files (exact phrase, case-insensitive, with the matching
/// line), plus Spotlight's content index for documents we can't read as text (PDF, Word, Pages, Keynote…).
public enum ContentSearch {
    public static let textExts: Set<String> = Set(QueryParser.kinds["code"]!).union([
        "txt", "md", "markdown", "csv", "tsv", "log", "xml", "plist", "ini", "cfg", "conf", "env", "properties",
        "htm", "rst", "tex", "srt", "vtt", "bib", "org", "adoc", "gradle", "cmake", "mk", "dockerfile", "tf", "proto", "graphql",
    ])

    // MARK: text scan

    /// Scans `files` for `phrase` (ASCII case-insensitive; other characters exact). Stops after `limit` hits.
    public static func scanText(_ files: [(path: String, mtime: Int)], phrase: String, limit: Int,
                                isCancelled: @escaping () -> Bool) -> [ContentHit] {
        let needle = Array(phrase.utf8).map(lower)
        guard !needle.isEmpty, !files.isEmpty else { return [] }
        let lock = NSLock()
        var hits: [ContentHit] = []
        var found = 0
        let workers = min(files.count, max(2, ProcessInfo.processInfo.activeProcessorCount))
        var next = 0
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            let cap = 8 * 1024 * 1024 + 1
            // mapped, not malloc'ed: malloc keeps large freed blocks, which left ~150 MB behind after every search
            guard let rawMap = mmap(nil, cap, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), rawMap != MAP_FAILED else { return }
            defer { munmap(rawMap, cap) }
            guard let lowMap = mmap(nil, cap, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), lowMap != MAP_FAILED else { return }
            defer { munmap(lowMap, cap) }
            let raw = rawMap.assumingMemoryBound(to: UInt8.self), low = lowMap.assumingMemoryBound(to: UInt8.self)
            while true {
                lock.lock()
                if next >= files.count || found >= limit { lock.unlock(); break }
                let i = next; next += 1
                lock.unlock()
                if isCancelled() { break }
                let f = files[i]
                let n = readFile(f.path, into: raw, cap: cap - 1)
                if n <= 0 { continue }
                // skip binaries: NUL byte in the first 4 KB
                if memchr(raw, 0, min(n, 4096)) != nil { continue }
                for k in 0..<n { low[k] = lower(raw[k]) }
                let hit = needle.withUnsafeBufferPointer { memmem(low, n, $0.baseAddress!, $0.count) }
                guard let hit else { continue }
                let off = UnsafeRawPointer(hit) - UnsafeRawPointer(low)
                // line number + line bounds
                var line = 1, p = 0
                while let nl = memchr(raw + p, 0x0A, off - p) { line += 1; p = UnsafeRawPointer(nl) - UnsafeRawPointer(raw) + 1 }
                let ls = p
                var le = off
                while le < n && raw[le] != 0x0A && raw[le] != 0x0D { le += 1 }
                let snippet = makeSnippet(raw, ls, le, matchAt: off, len: needle.count)
                lock.lock()
                if found < limit { hits.append(ContentHit(path: f.path, mtime: f.mtime, line: line, snippet: snippet, fromSpotlight: false)); found += 1 }
                lock.unlock()
            }
        }
        return hits
    }

    @inline(__always) static func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b | 0x20 : b }

    private static func readFile(_ path: String, into buf: UnsafeMutablePointer<UInt8>, cap: Int) -> Int {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        if fd < 0 { return -1 }
        defer { close(fd) }
        var total = 0
        while total < cap {
            let r = read(fd, buf + total, cap - total)
            if r <= 0 { break }
            total += r
        }
        return total
    }

    private static func makeSnippet(_ raw: UnsafeMutablePointer<UInt8>, _ ls: Int, _ le: Int, matchAt off: Int, len: Int) -> String {
        // keep ~120 chars centred on the match, trimmed
        // start a little before the match so it stays visible in a narrow row; cap the tail
        var s = ls
        while s < off && (raw[s] == 0x20 || raw[s] == 0x09) { s += 1 }   // skip indentation
        if off - s > 28 { s = off - 24 }
        let e = min(le, off + len + 100)
        var str = String(decoding: UnsafeBufferPointer(start: raw + s, count: max(0, e - s)), as: UTF8.self)
        str = str.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespaces)
        if s > ls { str = "…" + str }
        if e < le { str += "…" }
        return str
    }

    // MARK: Spotlight

    /// Content-index search via mdfind: every word must appear (word-prefix, case/diacritic-insensitive).
    public static func spotlight(phrase: String, scope: String, limit: Int, isCancelled: @escaping () -> Bool) -> [String] {
        let words = phrase.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
        guard !words.isEmpty else { return [] }
        let q = words.map { "kMDItemTextContent == \"\($0.replacingOccurrences(of: "\"", with: ""))*\"cdw" }.joined(separator: " && ")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", scope, q]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        var paths: [String] = []
        var buffer = Data()
        let h = out.fileHandleForReading
        while true {
            let chunk = h.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { paths.append(line) }
            }
            if paths.count >= limit || isCancelled() { p.terminate(); break }
        }
        p.waitUntilExit()
        return Array(paths.prefix(limit))
    }

    // MARK: combined

    /// Runs the text scan and Spotlight in parallel and merges them (text hits keep their line + snippet).
    /// `accept` filters Spotlight paths (scope, excluded folders, extension filters…).
    public static func search(phrase: String, textFiles: [(path: String, mtime: Int)], scope: String, limit: Int,
                              accept: @escaping (String) -> Bool, isCancelled: @escaping () -> Bool) -> [ContentHit] {
        var text: [ContentHit] = [], spot: [String] = []
        let g = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: g) { text = scanText(textFiles, phrase: phrase, limit: limit, isCancelled: isCancelled) }
        DispatchQueue.global(qos: .userInitiated).async(group: g) { spot = spotlight(phrase: phrase, scope: scope, limit: limit * 2, isCancelled: isCancelled) }
        g.wait()
        var seen = Set(text.map(\.path))
        var docs: [ContentHit] = []
        for p in spot where !seen.contains(p) && accept(p) {
            // text-like files the scan already covered and didn't match: Spotlight matched words, not the phrase — skip
            if textExts.contains((p as NSString).pathExtension.lowercased()) { continue }
            seen.insert(p)
            let m = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } ?? 0
            docs.append(ContentHit(path: p, mtime: m ?? 0, line: nil, snippet: nil, fromSpotlight: true))
        }
        return Array((text + docs).sorted { $0.mtime > $1.mtime }.prefix(limit))
    }
}
