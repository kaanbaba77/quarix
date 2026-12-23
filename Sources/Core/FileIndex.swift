import Darwin
import Foundation
import CoreServices

// MARK: - Storage

public struct IEntry {
    public var nameOff: UInt32
    public var foldOff: UInt32
    public var parent: Int32
    public var mtime: UInt32
    public var sizeKB: UInt32      // file size in KiB (rounded up), 0 for folders
    public var nameLen: UInt16
    public var foldLen: UInt16
    public var flags: UInt8
    public var depth: UInt8
}

public enum EFlag {
    public static let dir: UInt8 = 1, dead: UInt8 = 2, root: UInt8 = 4, hidden: UInt8 = 8, link: UInt8 = 16, package: UInt8 = 32
}

@inline(__always) func kb(_ bytes: Int64) -> UInt32 { UInt32(clamping: (bytes + 1023) / 1024) }

/// Immutable snapshot. Searches read a snapshot lock-free; updates publish a new one.
public final class IndexData {
    public let entries: [IEntry]
    public let names: [UInt8]   // display names, concatenated
    public let fold: [UInt8]    // folded names, each followed by a 0 byte; starts with 0
    public let liveCount: Int
    init(entries: [IEntry], names: [UInt8], fold: [UInt8]) {
        self.entries = entries; self.names = names; self.fold = fold
        var c = 0
        for e in entries where e.flags & (EFlag.dead | EFlag.root) == 0 { c += 1 }
        liveCount = c
    }
    static let empty = IndexData(entries: [], names: [], fold: [0])

    /// Deleted and rescanned items only get a "dead" flag; past this share they're worth dropping.
    static func needsCompaction(total: Int, dead: Int) -> Bool { dead > 2000 && dead > (total - dead) / 4 }

    /// Copies only live entries into exactly-sized arrays. Order is kept (parents before children, foldOff ascending).
    /// Reads raw memory so a cache file can be compacted straight from its mapping. `remap`: old index → new, -1 = dropped.
    static func compact(entries E: UnsafeRawPointer, count: Int, names N: UnsafePointer<UInt8>, fold F: UnsafePointer<UInt8>)
        -> (data: IndexData, remap: [Int32]) {
        let stride = MemoryLayout<IEntry>.stride
        @inline(__always) func at(_ i: Int) -> IEntry { E.loadUnaligned(fromByteOffset: i * stride, as: IEntry.self) }
        var remap = [Int32](repeating: -1, count: count)
        var live = 0, nb = 0, fb = 1
        for i in 0..<count {
            let e = at(i)
            // a child of a dropped entry goes too
            if e.flags & EFlag.dead != 0 || (e.parent >= 0 && remap[Int(e.parent)] < 0) { continue }
            remap[i] = Int32(live); live += 1; nb += Int(e.nameLen); fb += Int(e.foldLen) + 1
        }
        var entries: [IEntry] = [], names: [UInt8] = [], fold: [UInt8] = []
        entries.reserveCapacity(live); names.reserveCapacity(nb); fold.reserveCapacity(fb)
        fold.append(0)
        for i in 0..<count where remap[i] >= 0 {
            var e = at(i)
            let no = UInt32(names.count), fo = UInt32(fold.count)
            names.append(contentsOf: UnsafeBufferPointer(start: N + Int(e.nameOff), count: Int(e.nameLen)))
            fold.append(contentsOf: UnsafeBufferPointer(start: F + Int(e.foldOff), count: Int(e.foldLen)))
            fold.append(0)
            e.nameOff = no; e.foldOff = fo
            if e.parent >= 0 { e.parent = remap[Int(e.parent)] }
            entries.append(e)
        }
        return (IndexData(entries: entries, names: names, fold: fold), remap)
    }

    public func name(_ i: Int) -> String {
        let e = entries[i]
        return names.withUnsafeBufferPointer {
            String(decoding: UnsafeBufferPointer(rebasing: $0[Int(e.nameOff)..<Int(e.nameOff) + Int(e.nameLen)]), as: UTF8.self)
        }
    }

    public func path(_ i: Int) -> String {
        var comps: [String] = []
        var j = i
        while j >= 0 {
            comps.append(name(j))
            if entries[j].flags & EFlag.root != 0 { break }
            j = Int(entries[j].parent)
        }
        return comps.reversed().joined(separator: "/")
    }
}

// MARK: - Rules

public struct ScanRules {
    public var excludeNames: Set<String>
    public var excludePaths: Set<String>
    /// Folders macOS guards with a privacy prompt (Desktop, Documents, Downloads, iCloud, volumes).
    /// They're scanned in a second phase so a pending prompt never blocks the rest of the index.
    public var protectedPaths: Set<String>
    public var packageExts: Set<String> = ["app", "framework", "bundle", "photoslibrary", "musiclibrary", "tvlibrary",
                                           "xcodeproj", "xcworkspace", "pkg", "plugin", "kext", "appex", "xcarchive",
                                           "imovielibrary", "photobooth", "rtfd", "sparsebundle", "playground", "logicx",
                                           "band", "fcpbundle", "lrdata", "lrlibrary", "dSYM", "docarchive", "mlmodelc"]
    public init(excludeNames: Set<String>, excludePaths: Set<String>, protectedPaths: Set<String> = []) {
        self.excludeNames = excludeNames; self.excludePaths = excludePaths; self.protectedPaths = protectedPaths
    }

    func isPackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return packageExts.contains(String(name[name.index(after: dot)...]))
    }
}

// MARK: - Parallel scanner

final class Scanner {
    struct Item { var nameOff: UInt32; var foldOff: UInt32; var mtime: UInt32; var sizeKB: UInt32; var nameLen: UInt16; var foldLen: UInt16; var flags: UInt8; var child: Int32 }
    final class Node {
        let path: String; let depth: Int
        var names: [UInt8] = []; var fold: [UInt8] = []; var items: [Item] = []
        init(path: String, depth: Int) { self.path = path; self.depth = depth }
    }

    private let cond = NSCondition()
    private var nodes: [Node] = []
    private var pending: [Int32] = []
    private var active = 0
    private let rules: ScanRules
    private let deferProtected: Bool
    private(set) var rootReadable = true
    private(set) var deferred: [String] = []

    init(rules: ScanRules, deferProtected: Bool) { self.rules = rules; self.deferProtected = deferProtected }

    /// Scans everything below `root` (exclusive). Node 0 is `root` itself.
    func run(root: String, depth: Int) -> [Node] {
        nodes = [Node(path: root, depth: depth)]
        pending = [0]
        active = 0
        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
        DispatchQueue.concurrentPerform(iterations: workers) { _ in worker() }
        let r = nodes
        nodes = []
        return r
    }

    private func worker() {
        var childDirs: [(Int, String)] = []
        var deferredHere: [String] = []
        while true {
            cond.lock()
            while pending.isEmpty && active > 0 { cond.wait() }
            if pending.isEmpty { cond.broadcast(); cond.unlock(); return }
            let id = pending.removeLast()
            active += 1
            let node = nodes[Int(id)]
            cond.unlock()

            childDirs.removeAll(keepingCapacity: true)
            deferredHere.removeAll(keepingCapacity: true)
            let base = node.path == "/" ? "" : node.path
            let ok = DirLister.enumerate(node.path) { name, isDir, isLink, hidden, mtime, size in
                var flags: UInt8 = 0
                if isDir { flags |= EFlag.dir }
                if isLink { flags |= EFlag.link }
                if hidden { flags |= EFlag.hidden }
                let nameOff = UInt32(node.names.count)
                node.names.append(contentsOf: name)
                let foldOff = UInt32(node.fold.count)
                Fold.fold(name, into: &node.fold)
                let foldLen = UInt16(clamping: node.fold.count - Int(foldOff))
                var item = Item(nameOff: nameOff, foldOff: foldOff, mtime: UInt32(clamping: mtime), sizeKB: isDir ? 0 : kb(size),
                                nameLen: UInt16(clamping: name.count), foldLen: foldLen, flags: flags, child: -1)
                if isDir {
                    let s = String(decoding: name, as: UTF8.self)
                    if rules.isPackage(s) {
                        item.flags |= EFlag.package
                    } else if !hidden && !rules.excludeNames.contains(s) && node.depth < 60 {
                        let full = base + "/" + s
                        if rules.excludePaths.contains(full) {
                        } else if deferProtected && rules.protectedPaths.contains(full) {
                            deferredHere.append(full)
                        } else {
                            childDirs.append((node.items.count, full))
                        }
                    }
                }
                node.items.append(item)
            }

            cond.lock()
            if id == 0 && !ok { rootReadable = false }
            deferred.append(contentsOf: deferredHere)
            for (i, p) in childDirs {
                let nid = Int32(nodes.count)
                nodes.append(Node(path: p, depth: node.depth + 1))
                node.items[i].child = nid
                pending.append(nid)
            }
            active -= 1
            cond.broadcast()
            cond.unlock()
        }
    }
}

/// Appends scanned nodes into flat arrays (BFS so a parent always precedes its children).
func assemble(_ nodes: [Scanner.Node], parentIdx: Int32,
              entries: inout [IEntry], names: inout [UInt8], fold: inout [UInt8],
              dirMap: inout [String: Int32]) {
    guard !nodes.isEmpty else { return }
    var queue: [(Int32, Int32)] = [(0, parentIdx)]
    var qi = 0
    while qi < queue.count {
        let (nid, pidx) = queue[qi]; qi += 1
        let node = nodes[Int(nid)]
        let depth = UInt8(clamping: node.depth + 1)
        let nb = UInt32(names.count)
        names.append(contentsOf: node.names)
        for it in node.items {
            let off = UInt32(fold.count)
            fold.append(contentsOf: node.fold[Int(it.foldOff)..<Int(it.foldOff) + Int(it.foldLen)])
            fold.append(0)
            let idx = Int32(entries.count)
            entries.append(IEntry(nameOff: nb + it.nameOff, foldOff: off, parent: pidx, mtime: it.mtime, sizeKB: it.sizeKB,
                                  nameLen: it.nameLen, foldLen: it.foldLen, flags: it.flags, depth: depth))
            if it.child >= 0 {
                queue.append((it.child, idx))
                dirMap[nodes[Int(it.child)].path] = idx
            } else if it.flags & EFlag.dir != 0 && it.flags & EFlag.package == 0 {
                // un-descended directory (deferred/excluded): still addressable for later merges
                let p = node.path == "/" ? "" : node.path
                let n = String(decoding: node.names[Int(it.nameOff)..<Int(it.nameOff) + Int(it.nameLen)], as: UTF8.self)
                dirMap[p + "/" + n] = idx
            }
        }
    }
}

// MARK: - Search types

public struct SearchHit {
    public let path: String
    public let name: String
    public let isDir: Bool
    public let isPackage: Bool
    public let mtime: Int
    public let size: Int64
    public let score: Int
    public let fuzzy: Bool          // matched only with typo tolerance
    public init(path: String, name: String, isDir: Bool, isPackage: Bool, mtime: Int, size: Int64 = 0, score: Int, fuzzy: Bool = false) {
        self.path = path; self.name = name; self.isDir = isDir; self.isPackage = isPackage; self.mtime = mtime; self.size = size
        self.score = score; self.fuzzy = fuzzy
    }
}

// MARK: - Index

public final class FileIndex {
    public let roots: [String]
    let rules: ScanRules
    private let lock = NSLock()
    private var _data = IndexData.empty
    private let queue = DispatchQueue(label: "index.update", qos: .utility)
    private let protectedQueue = DispatchQueue(label: "index.protected", qos: .utility)
    private var dirMap: [String: Int32] = [:]
    private var pendingProtected: Set<String> = []     // index-queue only
    private var stream: FSEventStreamRef?
    private let cacheURL: URL
    private var dirty = false
    private var stopped = false
    public private(set) var lastScanDuration: Double = 0
    public private(set) var isScanning = false
    /// Protected folders macOS hasn't let us read yet (prompt pending or denied).
    public private(set) var waitingForPermission: [String] = []
    public var onChange: (() -> Void)?
    public var debug = false

    public var data: IndexData { lock.lock(); defer { lock.unlock() }; return _data }
    private func publish(_ d: IndexData) { lock.lock(); _data = d; lock.unlock(); onChange?() }

    /// Publishes updated arrays (index queue only). Drops dead entries once they pile up, and spare array capacity,
    /// so the index stays proportional to the files that exist however long the app runs.
    private func commit(_ entries: [IEntry], _ names: [UInt8], _ fold: [UInt8]) {
        var dead = 0
        for e in entries where e.flags & EFlag.dead != 0 { dead += 1 }
        let slack = entries.capacity > entries.count + entries.count / 4 + 4096
        guard slack || IndexData.needsCompaction(total: entries.count, dead: dead) else {
            publish(IndexData(entries: entries, names: names, fold: fold)); return
        }
        let (d, remap) = entries.withUnsafeBytes { E in names.withUnsafeBufferPointer { N in fold.withUnsafeBufferPointer { F in
            // an empty array has no base address; the root entry always makes these non-empty in practice
            IndexData.compact(entries: E.baseAddress!, count: entries.count, names: N.baseAddress!, fold: F.baseAddress!)
        } } }
        dirMap = dirMap.compactMapValues { let n = remap[Int($0)]; return n < 0 ? nil : n }
        publish(d)
    }

    public init(roots: [String], rules: ScanRules, cacheURL: URL) {
        self.roots = roots; self.rules = rules; self.cacheURL = cacheURL
    }

    /// Loads the on-disk cache (instant results), then rescans everything in the background and watches for changes.
    public func start() {
        queue.async {
            if let d = self.loadCache() { self.publish(d) }
            self.fullScan()
        }
    }

    public func stop() {
        stopped = true
        queue.async {
            if let s = self.stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); self.stream = nil }
        }
    }

    public func rescan() { queue.async { self.fullScan() } }

    /// Re-attempts protected folders (call after the user grants access).
    public func retryProtected() {
        queue.async {
            let todo = self.waitingForPermission.filter { !self.pendingProtected.contains($0) }
            guard !todo.isEmpty else { return }
            self.scanProtected(todo)
        }
    }

    // Phase 1: everything except protected folders (never blocks on a privacy prompt).
    private func fullScan() {
        guard !stopped else { return }
        isScanning = true
        let since = FSEventsGetCurrentEventId()
        let t0 = CFAbsoluteTimeGetCurrent()
        var entries: [IEntry] = []; var names: [UInt8] = []; var fold: [UInt8] = [0]
        var dm: [String: Int32] = [:]
        var deferred: [String] = []
        entries.reserveCapacity(data.liveCount + 1024)
        for root in roots {
            let rootIdx = Int32(entries.count)
            let rb = Array(root.utf8)
            entries.append(IEntry(nameOff: UInt32(names.count), foldOff: UInt32(fold.count), parent: -1, mtime: 0, sizeKB: 0,
                                  nameLen: UInt16(clamping: rb.count), foldLen: 0, flags: EFlag.root | EFlag.dir, depth: 0))
            names.append(contentsOf: rb); fold.append(0)
            dm[root] = rootIdx
            if rules.protectedPaths.contains(root) { deferred.append(root); continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            let sc = Scanner(rules: rules, deferProtected: true)
            let nodes = sc.run(root: root, depth: 0)
            deferred += sc.deferred
            assemble(nodes, parentIdx: rootIdx, entries: &entries, names: &names, fold: &fold, dirMap: &dm)
        }
        dirMap = dm
        // keep previously-indexed protected content visible until its fresh scan lands
        let old = data
        if !deferred.isEmpty && old.entries.count > 1 { carryOver(deferred, from: old, entries: &entries, names: &names, fold: &fold) }
        commit(entries, names, fold)
        lastScanDuration = CFAbsoluteTimeGetCurrent() - t0
        isScanning = false
        releaseSoon()
        startWatching(since: since)
        if deferred.isEmpty { saveCache() } else { scanProtected(deferred) }
    }

    /// Copies the cached subtree of each deferred folder into the fresh arrays (so results don't vanish while a prompt is pending).
    private func carryOver(_ paths: [String], from old: IndexData, entries: inout [IEntry], names: inout [UInt8], fold: inout [UInt8]) {
        // map old dir index -> path for the deferred roots
        var oldIdx: [Int32: Int32] = [:]   // old index -> new index
        for p in paths {
            guard let newIdx = dirMap[p], let o = Self.resolve(p, in: old) else { continue }
            oldIdx[o] = newIdx
        }
        guard !oldIdx.isEmpty, let start = oldIdx.keys.min() else { return }
        old.names.withUnsafeBufferPointer { N in
            for i in Int(start + 1)..<old.entries.count {
                let e = old.entries[i]
                guard e.flags & EFlag.dead == 0, let np = oldIdx[e.parent] else { continue }
                let off = UInt32(fold.count)
                fold.append(contentsOf: old.fold[Int(e.foldOff)..<Int(e.foldOff) + Int(e.foldLen)]); fold.append(0)
                let nOff = UInt32(names.count)
                names.append(contentsOf: UnsafeBufferPointer(rebasing: N[Int(e.nameOff)..<Int(e.nameOff) + Int(e.nameLen)]))
                var ne = e; ne.parent = np; ne.foldOff = off; ne.nameOff = nOff
                oldIdx[Int32(i)] = Int32(entries.count)
                entries.append(ne)
            }
        }
    }

    // Phase 2: protected folders, each may block on a macOS privacy prompt — runs off the update queue.
    private func scanProtected(_ paths: [String]) {
        pendingProtected.formUnion(paths)
        waitingForPermission = Array(Set(waitingForPermission).union(paths))
        for p in paths {
            protectedQueue.async { [weak self] in
                guard let self, !self.stopped else { return }
                let sc = Scanner(rules: self.rules, deferProtected: false)
                let depth = self.roots.contains(p) ? 0 : p.split(separator: "/").count - (self.roots.first { p.hasPrefix($0 + "/") }?.split(separator: "/").count ?? 0)
                let nodes = sc.run(root: p, depth: depth)
                let readable = sc.rootReadable
                self.queue.async {
                    self.pendingProtected.remove(p)
                    guard readable else { if self.debug { print("no access:", p) }; return }
                    self.waitingForPermission.removeAll { $0 == p }
                    guard let idx = self.dirMap[p] else { return }
                    var entries = self.data.entries, names = self.data.names, fold = self.data.fold
                    // drop carried-over / stale children, then merge the fresh scan
                    var kill: [Int] = []
                    for i in Int(idx + 1)..<entries.count where entries[i].parent == idx && entries[i].flags & EFlag.dead == 0 { kill.append(i) }
                    if !kill.isEmpty { self.markDead(kill, &entries) }
                    assemble(nodes, parentIdx: idx, entries: &entries, names: &names, fold: &fold, dirMap: &self.dirMap)
                    self.commit(entries, names, fold)
                    self.dirty = true
                    self.releaseSoon()
                    if self.pendingProtected.isEmpty { self.saveCache() }
                }
            }
        }
    }

    // MARK: Search

    public func search(_ query: String, limit: Int = 40, scope: String? = nil,
                       isCancelled: () -> Bool = { false }) -> [SearchHit] {
        var f = SearchFilter()
        f.scope = scope
        return search(text: query, filter: f, limit: limit, isCancelled: isCancelled)
    }

    public func search(text query: String, filter: SearchFilter, limit: Int = 40,
                       isCancelled: () -> Bool = { false }) -> [SearchHit] {
        let d = data
        let tokens = query.split(separator: " ").map { Fold.foldBytes(String($0)) }.filter { !$0.isEmpty }
        guard d.entries.count > 1, !tokens.isEmpty || !filter.isEmpty else { return [] }
        let primaryI = tokens.indices.max(by: { tokens[$0].count < tokens[$1].count })
        let primary: [UInt8] = primaryI.map { tokens[$0] } ?? []
        let others = tokens.enumerated().filter { $0.offset != primaryI }.map { $0.element }

        var scopeIdx: Int32 = -1
        var scopeDepth = 0
        if let scope = filter.scope {
            guard let s = Self.resolve(scope, in: d) else { return [] }
            scopeIdx = s; scopeDepth = Int(d.entries[Int(s)].depth)
        }

        let now = UInt32(clamping: Int(Date().timeIntervalSince1970))
        let n = d.entries.count
        let chunks = max(1, min(ProcessInfo.processInfo.activeProcessorCount * 2, n / 20000))
        var partial = [[(Int32, Int32)]](repeating: [], count: chunks)
        let byRecency = primary.isEmpty

        d.entries.withUnsafeBufferPointer { E in
        d.fold.withUnsafeBufferPointer { F in
        partial.withUnsafeMutableBufferPointer { P in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let eStart = n * c / chunks, eEnd = n * (c + 1) / chunks
                guard eStart < eEnd else { return }
                var top: [(Int32, Int32)] = []; top.reserveCapacity(limit + 1)
                var minScore = Int32.min
                let base = F.baseAddress!
                var iter = 0

                func consider(_ ei: Int, matchOff: Int) {
                    let e = E[ei]
                    if e.flags & (EFlag.dead | EFlag.root) != 0 { return }
                    let fStart = Int(e.foldOff), fLen = Int(e.foldLen)
                    for t in others {
                        let found = t.withUnsafeBufferPointer { memmem(base + fStart, fLen, $0.baseAddress!, $0.count) }
                        if found == nil { return }
                    }
                    if !filter.isEmpty && !filter.matches(e, F, E) { return }
                    if scopeIdx >= 0 {
                        var j = Int32(ei), inside = false
                        while j >= 0 && Int(E[Int(j)].depth) >= scopeDepth {
                            if j == scopeIdx { inside = true; break }
                            j = E[Int(j)].parent
                        }
                        if !inside || Int32(ei) == scopeIdx { return }
                    }
                    var s: Int32 = 0
                    if byRecency {
                        s = Int32(clamping: Int(e.mtime) / 3600)        // newest first
                        s -= Int32(e.depth)
                    } else {
                        let pos = matchOff - fStart
                        if pos == 0 { s += 60 } else {
                            let p = F[matchOff - 1]
                            if p == 0x20 || p == 0x2D || p == 0x5F || p == 0x2E || p == 0x28 || p == 0x5B { s += 35 } else { s += 8 }
                        }
                        if fLen == primary.count { s += 90 }
                        else if pos == 0 && (F[fStart + primary.count] == 0x2E) { s += 70 }
                        s -= Int32(min(fLen, 80) / 2)
                        s -= Int32(e.depth) * 2
                        if e.flags & EFlag.dir != 0 { s += 6 }
                        if e.flags & EFlag.package != 0 { s += 8 }
                        if e.flags & EFlag.hidden != 0 { s -= 30 }
                        let age = now &- e.mtime
                        if e.mtime > 0 && age < 172_800 { s += 16 } else if age < 1_209_600 { s += 8 } else if age < 7_776_000 { s += 3 }
                    }
                    if top.count < limit || s > minScore {
                        top.append((s, Int32(ei)))
                        if top.count > limit {
                            var mi = 0
                            for k in 1..<top.count where top[k].0 < top[mi].0 { mi = k }
                            top.swapAt(mi, top.count - 1); top.removeLast()
                        }
                        if top.count == limit { minScore = top.min(by: { $0.0 < $1.0 })!.0 }
                    }
                }

                if byRecency {
                    for ei in eStart..<eEnd {
                        iter &+= 1
                        if iter & 4095 == 0 && isCancelled() { break }
                        consider(ei, matchOff: Int(E[ei].foldOff))
                    }
                } else {
                    let blobEnd = eEnd < n ? Int(E[eEnd].foldOff) : F.count
                    var cursor = Int(E[eStart].foldOff)
                    var ei = eStart
                    primary.withUnsafeBufferPointer { T in
                        while cursor < blobEnd {
                            iter &+= 1
                            if iter & 1023 == 0 && isCancelled() { return }
                            guard let hit = memmem(base + cursor, blobEnd - cursor, T.baseAddress!, T.count) else { break }
                            let off = UnsafeRawPointer(hit) - UnsafeRawPointer(base)
                            var lo = ei, hi = eEnd - 1
                            while lo < hi {
                                let mid = (lo + hi + 1) >> 1
                                if Int(E[mid].foldOff) <= off { lo = mid } else { hi = mid - 1 }
                            }
                            ei = lo
                            cursor = Int(E[ei].foldOff) + Int(E[ei].foldLen) + 1
                            consider(ei, matchOff: off)
                        }
                    }
                }
                P[c] = top
            }
        }}}
        if isCancelled() { return [] }
        var merged = Array(partial.joined().sorted { a, b in
            a.0 != b.0 ? a.0 > b.0 : d.entries[Int(a.1)].foldLen < d.entries[Int(b.1)].foldLen
        }.prefix(limit))
        // Typo tolerance: only when exact matches are scarce, so normal searches stay precise.
        var fuzzyIdx = Set<Int32>()
        if !primary.isEmpty && merged.count < min(limit, 10) && tokens.contains(where: { $0.count >= 4 }) {
            let extra = fuzzyPass(d, tokens: tokens, filter: filter, scopeIdx: scopeIdx, scopeDepth: scopeDepth,
                                  limit: limit - merged.count, now: now, isCancelled: isCancelled)
            for (_, i) in extra { fuzzyIdx.insert(i) }
            merged += extra
        }
        return merged.map { (s, i) in
            let e = d.entries[Int(i)]
            return SearchHit(path: d.path(Int(i)), name: d.name(Int(i)), isDir: e.flags & EFlag.dir != 0,
                             isPackage: e.flags & EFlag.package != 0, mtime: Int(e.mtime), size: Int64(e.sizeKB) * 1024,
                             score: Int(s), fuzzy: fuzzyIdx.contains(i))
        }
    }

    @inline(__always)
    private static func inScope(_ E: UnsafeBufferPointer<IEntry>, _ ei: Int, _ scopeIdx: Int32, _ scopeDepth: Int) -> Bool {
        if scopeIdx < 0 { return true }
        var j = Int32(ei)
        while j >= 0 && Int(E[Int(j)].depth) >= scopeDepth {
            if j == scopeIdx { return Int32(ei) != scopeIdx }
            j = E[Int(j)].parent
        }
        return false
    }

    /// Every token must appear in the name allowing its typo budget; at least one typo overall
    /// (exact matches were already found by the main pass).
    private func fuzzyPass(_ d: IndexData, tokens: [[UInt8]], filter: SearchFilter, scopeIdx: Int32, scopeDepth: Int,
                           limit: Int, now: UInt32, isCancelled: () -> Bool) -> [(Int32, Int32)] {
        guard limit > 0 else { return [] }
        let pats = tokens.map { ApproxPattern($0) }
        let n = d.entries.count
        let chunks = max(1, min(ProcessInfo.processInfo.activeProcessorCount * 2, n / 20000))
        var partial = [[(Int32, Int32)]](repeating: [], count: chunks)
        d.entries.withUnsafeBufferPointer { E in
        d.fold.withUnsafeBufferPointer { F in
        partial.withUnsafeMutableBufferPointer { P in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var top: [(Int32, Int32)] = []
                var minScore = Int32.min
                let base = F.baseAddress!
                for ei in (n * c / chunks)..<(n * (c + 1) / chunks) {
                    if ei & 4095 == 0 && isCancelled() { break }
                    let e = E[ei]
                    if e.flags & (EFlag.dead | EFlag.root) != 0 || e.foldLen == 0 { continue }
                    let fs = Int(e.foldOff), fl = Int(e.foldLen)
                    var total = 0, ok = true
                    for p in pats {
                        guard let t = p.typos(in: base + fs, fl) else { ok = false; break }
                        total += t
                    }
                    if !ok || total == 0 { continue }
                    if !filter.isEmpty && !filter.matches(e, F, E) { continue }
                    if !Self.inScope(E, ei, scopeIdx, scopeDepth) { continue }
                    var s: Int32 = 20 - Int32(total) * 25
                    s -= Int32(min(fl, 80) / 2)
                    s -= Int32(e.depth) * 2
                    if e.flags & EFlag.hidden != 0 { s -= 30 }
                    if e.flags & EFlag.package != 0 { s += 8 }
                    let age = now &- e.mtime
                    if e.mtime > 0 && age < 1_209_600 { s += 8 }
                    if top.count < limit || s > minScore {
                        top.append((s, Int32(ei)))
                        if top.count > limit {
                            var mi = 0
                            for k in 1..<top.count where top[k].0 < top[mi].0 { mi = k }
                            top.swapAt(mi, top.count - 1); top.removeLast()
                        }
                        if top.count == limit { minScore = top.min(by: { $0.0 < $1.0 })!.0 }
                    }
                }
                P[c] = top
            }
        }}}
        return Array(partial.joined().sorted { $0.0 > $1.0 }.prefix(limit))
    }

    /// Files worth scanning for content search: text/code by default (or the filter's extensions), size-capped.
    public func contentCandidates(filter: SearchFilter, defaultExts: Set<String>, maxKB: UInt32 = 8192) -> [(path: String, mtime: Int)] {
        let d = data
        var f = filter
        if f.exts.isEmpty { f.exts = defaultExts.map { Array($0.utf8) } }
        f.onlyFiles = true
        f.maxKB = min(f.maxKB, maxKB)
        if f.minKB == 0 { f.minKB = 0 }
        var scopeIdx: Int32 = -1, scopeDepth = 0
        if let scope = f.scope {
            guard let s = Self.resolve(scope, in: d) else { return [] }
            scopeIdx = s; scopeDepth = Int(d.entries[Int(s)].depth)
        }
        var out: [(String, Int)] = []
        d.entries.withUnsafeBufferPointer { E in
        d.fold.withUnsafeBufferPointer { F in
            for ei in 0..<E.count {
                let e = E[ei]
                if e.flags & (EFlag.dead | EFlag.root | EFlag.dir | EFlag.hidden | EFlag.link) != 0 { continue }
                if !f.matches(e, F, E) || !Self.inScope(E, ei, scopeIdx, scopeDepth) { continue }
                out.append((d.path(ei), Int(e.mtime)))
            }
        }}
        return out
    }

    /// Finds the entry index of a directory path by walking components.
    static func resolve(_ path: String, in d: IndexData) -> Int32? {
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var best: (Int32, String)?
        for (i, e) in d.entries.enumerated() where e.flags & EFlag.root != 0 && e.flags & EFlag.dead == 0 {
            let r = d.name(i)
            if (p == r || p.hasPrefix(r == "/" ? "/" : r + "/")) && r.count > (best?.1.count ?? -1) { best = (Int32(i), r) }
        }
        guard var (cur, rootPath) = best else { return nil }
        let rest = p.dropFirst(rootPath.count).split(separator: "/")
        for comp in rest {
            let want = Array(comp.utf8)
            var found: Int32 = -1
            d.names.withUnsafeBufferPointer { N in
                for i in Int(cur + 1)..<d.entries.count {
                    let e = d.entries[i]
                    if e.parent == cur && e.flags & EFlag.dead == 0 && Int(e.nameLen) == want.count &&
                        memcmp(N.baseAddress! + Int(e.nameOff), want, want.count) == 0 { found = Int32(i); break }
                }
            }
            if found < 0 { return nil }
            cur = found
        }
        rootPath = ""
        return cur
    }

    // MARK: Live updates (FSEvents)

    private func startWatching(since: FSEventStreamEventId) {
        guard stream == nil, !stopped else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let me = Unmanaged<FileIndex>.fromOpaque(info!).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self) as! [String]
            var list: [(String, Bool)] = []
            for i in 0..<count {
                let f = flags[i]
                if f & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                list.append((arr[i], f & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0))
            }
            me.handleEvents(list)
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, roots as CFArray, since, 0.5,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    private func inPending(_ p: String) -> Bool {
        pendingProtected.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    private func handleEvents(_ events: [(String, Bool)]) {
        if debug { print("FSEvents:", events.prefix(10)) }
        var targets: [String: Bool] = [:]
        for (raw, rec) in events {
            var p = raw
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            guard let root = roots.filter({ p == $0 || p.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { continue }
            if inPending(p) { continue }        // its own scan is in flight (maybe waiting on a privacy prompt)
            let rel = String(p.dropFirst(root.count))
            if rel.split(separator: "/").contains(where: { $0.hasPrefix(".") || rules.excludeNames.contains(String($0)) || rules.isPackage(String($0)) }) { continue }
            if rules.excludePaths.contains(where: { ($0.count > root.count) && (p == $0 || p.hasPrefix($0 + "/")) }) { continue }
            var cur = p
            var recursive = rec
            while dirMap[cur].map({ !isDead($0) }) != true {
                guard cur != root, let slash = cur.lastIndex(of: "/") else { break }
                cur = slash == cur.startIndex ? "/" : String(cur[..<slash])
                recursive = false
            }
            guard dirMap[cur] != nil, !waitingForPermission.contains(cur) else { continue }
            targets[cur] = (targets[cur] ?? false) || recursive
        }
        if debug { print("targets:", targets) }
        guard !targets.isEmpty else { return }
        var entries = data.entries, names = data.names, fold = data.fold
        var changed = false
        for (path, rec) in targets.sorted(by: { $0.key < $1.key }) {
            changed = updateDir(path, recursive: rec, &entries, &names, &fold) || changed
        }
        if changed {
            commit(entries, names, fold)
            dirty = true
            scheduleSave()
            releaseSoon()
        }
    }

    private func isDead(_ i: Int32) -> Bool { data.entries.indices.contains(Int(i)) ? data.entries[Int(i)].flags & EFlag.dead != 0 : true }

    private func updateDir(_ path: String, recursive: Bool,
                           _ entries: inout [IEntry], _ names: inout [UInt8], _ fold: inout [UInt8]) -> Bool {
        guard let idx = dirMap[path], Int(idx) < entries.count, entries[Int(idx)].flags & EFlag.dead == 0 else { return false }
        let depth = Int(entries[Int(idx)].depth)
        var existing: [String: Int] = [:]
        names.withUnsafeBufferPointer { N in
            for i in Int(idx + 1)..<entries.count where entries[i].parent == idx && entries[i].flags & EFlag.dead == 0 {
                let e = entries[i]
                existing[String(decoding: UnsafeBufferPointer(rebasing: N[Int(e.nameOff)..<Int(e.nameOff) + Int(e.nameLen)]), as: UTF8.self)] = i
            }
        }
        guard let listing = DirLister.list(path) else {
            if entries[Int(idx)].flags & EFlag.root != 0 { return false }
            if !FileManager.default.fileExists(atPath: path) { markDead([Int(idx)], &entries); dirMap[path] = nil; return true }
            return false
        }
        var kill: [Int] = []
        var addList: [RawEntry] = []
        var seen = Set<String>()
        for r in listing {
            seen.insert(r.name)
            if let i = existing[r.name] {
                let wasDir = entries[i].flags & EFlag.dir != 0
                if wasDir != r.isDir || (recursive && r.isDir) { kill.append(i); addList.append(r) }
                else { entries[i].mtime = UInt32(clamping: r.mtime); entries[i].sizeKB = r.isDir ? 0 : kb(r.size) }
            } else { addList.append(r) }
        }
        for (n, i) in existing where !seen.contains(n) { kill.append(i) }
        if !kill.isEmpty { markDead(kill, &entries) }
        let base = path == "/" ? "" : path
        for r in addList {
            var flags: UInt8 = r.isDir ? EFlag.dir : 0
            if r.isSymlink { flags |= EFlag.link }
            if r.isHidden { flags |= EFlag.hidden }
            let pkg = r.isDir && rules.isPackage(r.name)
            if pkg { flags |= EFlag.package }
            let nb = Array(r.name.utf8)
            let foldOff = UInt32(fold.count)
            nb.withUnsafeBufferPointer { Fold.fold($0, into: &fold) }
            let fl = fold.count - Int(foldOff)
            fold.append(0)
            let newIdx = Int32(entries.count)
            entries.append(IEntry(nameOff: UInt32(names.count), foldOff: foldOff, parent: idx, mtime: UInt32(clamping: r.mtime),
                                  sizeKB: r.isDir ? 0 : kb(r.size), nameLen: UInt16(clamping: nb.count), foldLen: UInt16(clamping: fl),
                                  flags: flags, depth: UInt8(clamping: depth + 1)))
            names.append(contentsOf: nb)
            if r.isDir && !pkg && !r.isHidden && !rules.excludeNames.contains(r.name) {
                let full = base + "/" + r.name
                if !rules.excludePaths.contains(full) {
                    dirMap[full] = newIdx
                    let nodes = Scanner(rules: rules, deferProtected: false).run(root: full, depth: depth + 1)
                    assemble(nodes, parentIdx: newIdx, entries: &entries, names: &names, fold: &fold, dirMap: &dirMap)
                }
            }
        }
        return !kill.isEmpty || !addList.isEmpty
    }

    private func markDead(_ idxs: [Int], _ entries: inout [IEntry]) {
        guard let start = idxs.min() else { return }
        for i in idxs { entries[i].flags |= EFlag.dead }
        entries.withUnsafeMutableBufferPointer { E in
            for i in (start + 1)..<E.count {
                let p = Int(E[i].parent)
                if p >= 0 && E[p].flags & EFlag.dead != 0 { E[i].flags |= EFlag.dead }
            }
        }
    }

    // MARK: Cache

    private var releaseScheduled = false
    /// After an update the previous snapshot and scan buffers are garbage: give them back once things settle.
    private func releaseSoon() {
        guard !releaseScheduled else { return }
        releaseScheduled = true
        queue.asyncAfter(deadline: .now() + 3) { self.releaseScheduled = false; Memory.release() }
    }

    private var saveScheduled = false
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + 120) { self.saveScheduled = false; if self.dirty { self.saveCache() } }
    }

    public func saveNow() { queue.sync { if dirty { saveCache() } } }

    private var rootsKey: String { (roots + rules.excludeNames.sorted() + rules.excludePaths.sorted()).joined(separator: "|") }
    private static let cacheVersion: UInt32 = 3

    private func saveCache() {
        let d = data
        var out = Data()
        out.reserveCapacity(4096 + d.entries.count * MemoryLayout<IEntry>.stride + d.names.count + d.fold.count)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { out.append(contentsOf: $0) } }
        let key = Array(rootsKey.utf8)
        put(UInt32(0x4D534958)); put(Self.cacheVersion)
        put(UInt64(d.entries.count)); put(UInt64(d.names.count)); put(UInt64(d.fold.count)); put(UInt64(key.count))
        out.append(contentsOf: key)
        d.entries.withUnsafeBytes { out.append(contentsOf: $0) }
        out.append(contentsOf: d.names)
        out.append(contentsOf: d.fold)
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? out.write(to: cacheURL, options: .atomic)
        dirty = false
    }

    private func loadCache() -> IndexData? {
        guard let raw = try? Data(contentsOf: cacheURL, options: .mappedIfSafe), raw.count > 40 else { return nil }
        return raw.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> IndexData? in
            var o = 0
            func get<T>(_: T.Type) -> T { let v = b.loadUnaligned(fromByteOffset: o, as: T.self); o += MemoryLayout<T>.size; return v }
            guard get(UInt32.self) == 0x4D534958, get(UInt32.self) == Self.cacheVersion else { return nil }
            let ec = Int(get(UInt64.self)), nc = Int(get(UInt64.self)), fc = Int(get(UInt64.self)), kc = Int(get(UInt64.self))
            let stride = MemoryLayout<IEntry>.stride
            guard o + kc + ec * stride + nc + fc == b.count else { return nil }
            guard String(decoding: b[o..<o + kc], as: UTF8.self) == rootsKey else { return nil }
            o += kc
            guard ec > 0 else { return nil }
            // compact while reading: caches written by older versions can be almost entirely dead entries
            let base = b.baseAddress! + o
            return IndexData.compact(entries: base, count: ec,
                                     names: (base + ec * stride).assumingMemoryBound(to: UInt8.self),
                                     fold: (base + ec * stride + nc).assumingMemoryBound(to: UInt8.self)).data
        }
    }
}
