import Foundation
import Core
func check(_ c: Bool, _ msg: String) { print(c ? "PASS" : "FAIL", msg) }
func fb(_ s: String) -> [UInt8] { Fold.foldBytes(s) }
let tmpDir = (NSTemporaryDirectory() as NSString).appendingPathComponent("quarix-bench")

// --- index memory (run: Bench memory): a folder that keeps being replaced must not grow the index
if CommandLine.arguments.contains("memory") {
    let r = tmpDir + "/mtest", fm = FileManager.default
    try? fm.removeItem(atPath: r)
    let rootPath = (r as NSString).resolvingSymlinksInPath
    for s in 0..<20 {
        try! fm.createDirectory(atPath: r + "/keep/d0/s\(s)", withIntermediateDirectories: true)
        for i in 0..<200 { fm.createFile(atPath: r + "/keep/d0/s\(s)/file_\(s)_\(i).txt", contents: Data("x".utf8)) }
    }
    fm.createFile(atPath: r + "/keep/anchor_note.txt", contents: Data("x".utf8))
    func wait(_ s: Double) { let e = Date().addingTimeInterval(s); while Date() < e { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) } }
    // FSEvents reports real paths (/private/var/…), so index the real path
    let real = rootPath.hasPrefix("/var/") ? "/private" + rootPath : rootPath
    let cache = URL(fileURLWithPath: r + ".bin")
    let ix = FileIndex(roots: [real], rules: ScanRules(excludeNames: [], excludePaths: []), cacheURL: cache)
    ix.start(); wait(1.5)
    let n0 = ix.data.liveCount
    check(n0 == 4023, "initial entries: \(n0)")
    var worst = 0
    for k in 0..<15 {
        try! fm.moveItem(atPath: r + "/keep/d\(k)", toPath: r + "/keep/d\(k + 1)")
        wait(1.0); worst = max(worst, ix.data.entries.count)
    }
    wait(1)
    check(ix.data.liveCount == n0, "same live count after 15 replacements: \(ix.data.liveCount)")
    check(worst < n0 * 3 / 2 + 2000, "arrays stay bounded: worst \(worst) entries (without cleanup: \(n0 * 16))")
    check(ix.data.entries.capacity < ix.data.entries.count * 3 / 2 + 5000, "no large spare capacity")
    let hit = ix.search("file_7_42").first
    check(hit?.path == real + "/keep/d15/s7/file_7_42.txt", "search path right after cleanup: \(hit?.path ?? "-")")
    fm.createFile(atPath: r + "/keep/d15/s3/brandnew_item.txt", contents: Data()); wait(1.2)
    check(ix.search("brandnew").first?.path == real + "/keep/d15/s3/brandnew_item.txt", "live updates still land in the right folder")
    check(ix.search("file_7", scope: real + "/keep/d15/s7").count == 40, "scoped search works")
    ix.saveNow(); ix.stop()
    let again = FileIndex(roots: [real], rules: ScanRules(excludeNames: [], excludePaths: []), cacheURL: cache)
    again.start(); wait(1)
    check(again.search("anchor_note").count == 1 && again.data.liveCount == n0 + 1, "reload from cache")
    again.stop()
    exit(0)
}

// --- update check (run: Bench versions)
if CommandLine.arguments.contains("versions") {
    check(Versions.isNewer("1.10.0", than: "1.9") && Versions.isNewer("2.0", than: "1.9.9") && !Versions.isNewer("1.2", than: "1.2.0")
          && !Versions.isNewer("1.0", than: "1.0.1"), "version comparison")
    let json = #"{"tag_name":"v1.3.0","html_url":"https://github.com/o/r/releases/tag/v1.3.0","assets":[{"browser_download_url":"https://github.com/o/r/releases/download/v1.3.0/Quarix-1.3.0.dmg.sha256"},{"browser_download_url":"https://github.com/o/r/releases/download/v1.3.0/Quarix-1.3.0.dmg"}]}"#
    let r = Versions.parseGitHubRelease(Data(json.utf8))
    check(r?.version == "1.3.0" && r?.dmg?.lastPathComponent == "Quarix-1.3.0.dmg", "parse GitHub release: \(r?.version ?? "-") \(r?.dmg?.lastPathComponent ?? "-")")
    check(Versions.parseGitHubRelease(Data(#"{"message":"Not Found"}"#.utf8)) == nil, "missing release → nil")
    let list = #"[{"tag_name":"v2.0.0","draft":true,"html_url":"https://x/2"},{"tag_name":"v1.1.0","prerelease":true,"draft":false,"html_url":"https://x/1"}]"#
    check(Versions.parseGitHubRelease(Data(list.utf8))?.version == "1.1.0", "release list: skips drafts, includes pre-releases")
    check(Versions.parseGitHubRelease(Data("[]".utf8)) == nil, "no releases → nil")
    exit(0)
}

// --- System Settings search (run: Bench settings)
if CommandLine.arguments.contains("settings") {
    let t = CFAbsoluteTimeGetCurrent()
    let items = SettingsCatalog.load()
    print(String(format: "loaded %d settings items in %.1fms (%d panes)", items.count, (CFAbsoluteTimeGetCurrent() - t) * 1000, items.filter(\.isPane).count))
    let expect: [(String, String)] = [("bluetooth", "Bluetooth"), ("wifi", "Wi‑Fi"), ("dark mode", "Appearance"), ("full disk", "Privacy"),
                                      ("night shift", "Displays"), ("text replacement", "Keyboard"), ("hot corners", "Desktop"),
                                      ("battery", "Battery"), ("trackpad", "Trackpad"), ("screen saver", "Lock Screen"), ("firewall", "Network"),
                                      ("login items", "Login Items"), ("resolution", "Displays"), ("volume", "Sound")]
    for (q, pane) in expect {
        let r = SettingsCatalog.search(items, q, limit: 3)
        let top = r.first.map { "\($0.0.title) [\($0.0.pane)] \($0.1)" } ?? "-"
        check(r.first.map { $0.0.pane.hasPrefix(pane) || $0.0.title.hasPrefix(pane) } ?? false, "settings “\(q)” → \(top)  url=\(r.first?.0.url ?? "-")")
    }
    check(SettingsCatalog.search(items, "invoice").isEmpty, "unrelated word finds no settings")
    exit(0)
}

// --- processes & ports (run: Bench procs)
if CommandLine.arguments.contains("procs") {
    let dir = tmpDir + "/ptest"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let srv = Process()
    srv.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    srv.arguments = ["-m", "http.server", "48731", "--bind", "127.0.0.1"]
    srv.currentDirectoryURL = URL(fileURLWithPath: dir)
    srv.standardOutput = FileHandle.nullDevice; srv.standardError = FileHandle.nullDevice
    try! srv.run()
    Thread.sleep(forTimeInterval: 1.2)
    var t = CFAbsoluteTimeGetCurrent()
    let ports = Processes.listeningPorts()
    let tp = (CFAbsoluteTimeGetCurrent() - t) * 1000
    t = CFAbsoluteTimeGetCurrent()
    let snap = Processes.snapshot()
    let ts = (CFAbsoluteTimeGetCurrent() - t) * 1000
    let mine = snap.first { $0.ports.contains(48731) }
    check(mine != nil, "found the test server on port 48731 (ports scan \(String(format: "%.1f", tp))ms, snapshot \(String(format: "%.1f", ts))ms, \(snap.count) processes, \(ports.count) listening)")
    if let m = mine {
        check(m.cwd.hasSuffix("ptest"), "server folder: \(m.cwd)")
        check(!m.exposed, "bound to 127.0.0.1 counts as local only")
        check(m.shortCommand.contains("http.server 48731"), "short command: \(m.shortCommand)")
        check(m.seconds >= 0 && m.rssKB > 0, "uptime \(m.seconds)s, memory \(m.rssKB) KB")
    }
    for p in snap where !p.ports.isEmpty { print("   :\(p.ports.map(String.init).joined(separator: ",")) \(p.name) pid \(p.pid) \(p.exposed ? "(network)" : "(local)") \(p.cwd)") }
    check(Processes.parseEtime("1-02:03:04") == 93784 && Processes.parseEtime("05:06") == 306, "etime parsing")
    srv.terminate(); srv.waitUntilExit()
    exit(0)
}

// --- batch rename (run: Bench rename)
if CommandLine.arguments.contains("rename") {
    let dir = tmpDir + "/rtest"
    try? FileManager.default.removeItem(atPath: dir)
    try! FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
    func mk(_ n: String) { FileManager.default.createFile(atPath: dir + "/" + n, contents: Data(n.utf8)) }
    func ls() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 != "sub" }.sorted() }
    func its(_ ns: [String]) -> [RenameItem] { ns.map { RenameItem(path: dir + "/" + $0, isDir: $0 == "sub", mtime: 1_700_000_000) } }
    for n in ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0010.JPG", "notes.txt", ".zshrc"] { mk(n) }
    var r = RenameRule()
    r.mode = .replace; r.find = "img_"; r.replacement = "Holiday "
    check(BatchRename.newNames(r, for: its(["IMG_0001.JPG"])).names == ["Holiday 0001.JPG"], "replace, case-insensitive")
    r.matchCase = true
    check(BatchRename.newNames(r, for: its(["IMG_0001.JPG"])).names == ["IMG_0001.JPG"], "replace, match case leaves it")
    r = RenameRule(); r.mode = .replace; r.regex = true; r.find = #"IMG_0*(\d+)"#; r.replacement = "Photo $1"
    check(BatchRename.newNames(r, for: its(["IMG_0010.JPG"])).names == ["Photo 10.JPG"], "regex with group")
    r.find = "("; check(BatchRename.newNames(r, for: its(["a.txt"])).error != nil, "bad regex reported")
    r = RenameRule(); r.mode = .replace; r.find = "JPG"; r.replacement = "jpg"
    check(BatchRename.newNames(r, for: its(["IMG_0001.JPG"])).names == ["IMG_0001.JPG"], "extension untouched by default")
    r.includeExtension = true
    check(BatchRename.newNames(r, for: its(["IMG_0001.JPG"])).names == ["IMG_0001.jpg"], "extension when included")
    r = RenameRule(); r.mode = .pattern; r.pattern = "Trip ###"; r.start = 1
    check(BatchRename.newNames(r, for: its(["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0010.JPG"])).names == ["Trip 001.JPG", "Trip 002.JPG", "Trip 003.JPG"], "pattern numbering")
    r.pattern = "{date} {name}"
    check(BatchRename.newNames(r, for: its(["notes.txt"])).names == ["2023-11-14 notes.txt"], "pattern date + name: \(BatchRename.newNames(r, for: its(["notes.txt"])).names)")
    r.pattern = "{folder}-#"
    check(BatchRename.newNames(r, for: its(["notes.txt"])).names == ["rtest-1.txt"], "pattern folder")
    r = RenameRule(); r.mode = .affix; r.prefix = "old_"; r.suffix = "_v2"
    check(BatchRename.newNames(r, for: its(["notes.txt", ".zshrc", "sub"])).names == ["old_notes_v2.txt", "old_.zshrc_v2", "old_sub_v2"], "affix keeps ext, dotfiles/folders whole")
    r = RenameRule(); r.mode = .changeCase; r.caseStyle = .title
    check(BatchRename.newNames(r, for: its(["my holiday photo.JPG"])).names == ["My Holiday Photo.JPG"], "title case")
    r.caseStyle = .sentence
    check(BatchRename.newNames(r, for: its(["MY HOLIDAY.txt"])).names == ["My holiday.txt"], "sentence case")
    // validation
    let v = BatchRename.validate(its(["IMG_0001.JPG", "IMG_0002.JPG", "notes.txt"]), ["same.JPG", "SAME.JPG", "IMG_0010.JPG"]) { FileManager.default.fileExists(atPath: $0) }
    check(v[0] == "Duplicate name" && v[1] == "Duplicate name" && v[2] == "Already exists", "validate duplicates + existing: \(v)")
    check(BatchRename.validate(its(["notes.txt"]), ["a/b.txt"]) { _ in false }[0] != nil, "validate slash")
    check(BatchRename.validate(its(["IMG_0001.JPG", "IMG_0002.JPG"]), ["IMG_0002.JPG", "IMG_0001.JPG"]) { FileManager.default.fileExists(atPath: $0) } == [nil, nil], "swap is allowed")
    // perform: swap + case-only + normal
    let res = BatchRename.perform([(dir + "/IMG_0001.JPG", dir + "/IMG_0002.JPG"), (dir + "/IMG_0002.JPG", dir + "/IMG_0001.JPG"),
                                   (dir + "/notes.txt", dir + "/Notes.txt"), (dir + "/IMG_0010.JPG", dir + "/Trip.JPG")])
    let c1 = (try? String(contentsOfFile: dir + "/IMG_0001.JPG", encoding: .utf8)) ?? ""
    check(res.error == nil && c1 == "IMG_0002.JPG" && ls() == [".zshrc", "IMG_0001.JPG", "IMG_0002.JPG", "Notes.txt", "Trip.JPG"], "perform swap/case/normal: \(ls()) err=\(res.error ?? "-")")
    // undo
    let back = BatchRename.perform(res.done.map { (from: $0.to, to: $0.from) })
    check(back.error == nil && ls() == [".zshrc", "IMG_0001.JPG", "IMG_0002.JPG", "IMG_0010.JPG", "notes.txt"], "undo restores: \(ls())")
    // never overwrite an outside file, and roll back
    mk("taken.txt")
    let bad = BatchRename.perform([(dir + "/IMG_0001.JPG", dir + "/first.JPG"), (dir + "/notes.txt", dir + "/taken.txt")])
    check(bad.error != nil && ls().contains("IMG_0001.JPG") && ls().contains("notes.txt") && !ls().contains("first.JPG"), "refuses overwrite + rolls back: \(ls())")
    exit(0)
}

// --- typo matcher unit cases
let cases: [(String, String, Int?)] = [
    ("invoise", "invoice_2024.pdf", 1),   // substitution
    ("invioce", "invoice_2024.pdf", 1),   // transposition
    ("pythn", "python_notes.txt", 1),     // deletion
    ("dissertattion", "dissertation-final", 1), // insertion
    ("recieve", "how to receive.md", 1),  // transposition
    ("budget", "budget.xlsx", 0),         // exact
    ("cat", "cut.txt", nil),              // too short for typos
    ("invoice", "random_photo.jpg", nil), // unrelated
    ("transcrpit", "Final Transcript.pdf", 1),
]
for (q, t, want) in cases {
    let got = ApproxPattern(fb(q)).typos(in: fb(t))
    check(got == want, "typo \(q) ~ \(t) → \(got.map(String.init) ?? "nil") (want \(want.map(String.init) ?? "nil"))")
}
// --- query parsing for content
let p1 = QueryParser.parse("\"quarterly revenue\" kind:doc")
check(p1.content == "quarterly revenue" && p1.text.isEmpty && p1.chips.contains("doc"), "parse quoted phrase + filter: \(p1.content ?? "-") \(p1.chips)")
let p2 = QueryParser.parse("\"half typed")
check(p2.content == "half typed", "parse unclosed quote")
check(QueryParser.parse("content:needle ext:swift").content == "needle", "parse content:")

// --- synthetic tree
let root = tmpDir + "/ctest"
try? FileManager.default.removeItem(atPath: root)
try! FileManager.default.createDirectory(atPath: root + "/a/b", withIntermediateDirectories: true)
func w(_ p: String, _ s: String) { try! s.write(toFile: root + p, atomically: true, encoding: .utf8) }
w("/a/invoice_march.txt", "hello")
w("/a/b/notes.md", "line one\nline two has The Secret Phrase inside\nline three")
w("/a/code.py", "def f():\n    return compute_total(x)\n")
FileManager.default.createFile(atPath: root + "/a/bin.dat", contents: Data([0, 1, 2]) + "secret phrase".data(using: .utf8)!)
let idx = FileIndex(roots: [root], rules: ScanRules(excludeNames: [], excludePaths: []), cacheURL: URL(fileURLWithPath: root + ".bin"))
idx.start()
let e = Date().addingTimeInterval(1); while Date() < e { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
let h1 = idx.search("invoise", limit: 20)
check(h1.first?.name == "invoice_march.txt" && h1.first?.fuzzy == true, "index typo search: \(h1.map { "\($0.name) fuzzy=\($0.fuzzy)" })")
check(idx.search("invoice", limit: 20).first?.fuzzy == false, "exact search not marked fuzzy")
check(idx.search("zzzzqqq", limit: 20).isEmpty, "garbage stays empty")
let files = idx.contentCandidates(filter: SearchFilter(), defaultExts: ContentSearch.textExts)
check(Set(files.map { ($0.path as NSString).lastPathComponent }) == ["invoice_march.txt", "notes.md", "code.py"], "content candidates exclude .dat: \(files.map(\.path))")
let c1 = ContentSearch.scanText(files, phrase: "secret phrase", limit: 10, isCancelled: { false })
check(c1.count == 1 && c1[0].line == 2 && c1[0].snippet == "line two has The Secret Phrase inside", "scan: \(c1.map { "\(($0.path as NSString).lastPathComponent):\($0.line!) \($0.snippet!)" })")
check(ContentSearch.scanText(files, phrase: "COMPUTE_TOTAL", limit: 10, isCancelled: { false }).first?.line == 2, "scan case-insensitive in code")

// --- real home: speed
let home = NSHomeDirectory()
let h = FileIndex(roots: [home], rules: ScanRules(excludeNames: ["node_modules", "__pycache__", "venv", "site-packages", ".build", "DerivedData"], excludePaths: [home + "/Library"]),
                  cacheURL: URL(fileURLWithPath: root + "-h.bin"))
h.start()
let e2 = Date().addingTimeInterval(1.5); while Date() < e2 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
for q in ["dissertattion", "transcrpit", "pythn projects", "invoice"] {
    let t = CFAbsoluteTimeGetCurrent()
    let r = h.search(q, limit: 40)
    print(String(format: "typo %-18@ %6.2fms %2d hits (%d fuzzy) top: %@", q as NSString, (CFAbsoluteTimeGetCurrent() - t) * 1000, r.count, r.filter(\.fuzzy).count, r.first?.name ?? "-"))
}
var t = CFAbsoluteTimeGetCurrent()
let cand = h.contentCandidates(filter: SearchFilter(), defaultExts: ContentSearch.textExts)
let tc = (CFAbsoluteTimeGetCurrent() - t) * 1000
for phrase in ["getattrlistbulk", "def main", "import numpy as np"] {
    t = CFAbsoluteTimeGetCurrent()
    let r = ContentSearch.search(phrase: phrase, textFiles: cand, scope: home, limit: 50, accept: { _ in true }, isCancelled: { false })
    print(String(format: "content %-20@ %7.1fms  %2d hits (%d spotlight) over %d text files (list %.1fms) e.g. %@", phrase as NSString,
                 (CFAbsoluteTimeGetCurrent() - t) * 1000, r.count, r.filter(\.fromSpotlight).count, cand.count, tc,
                 r.first.map { "\(($0.path as NSString).lastPathComponent):\($0.line ?? 0)" } ?? "-"))
}
