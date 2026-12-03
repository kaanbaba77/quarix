import Foundation
import Core

/// Background folder sizes for the Size column (Windows doesn't even do this; Finder only with "Calculate all sizes").
/// Walks with getattrlistbulk, at most 3 at a time, cached for 10 minutes, and abandons a walk as soon as no
/// window is showing that folder any more.
final class FolderSizer {
    static let shared = FolderSizer()
    private var cache: [String: (bytes: Int64, at: Date)] = [:]       // main thread only
    private var waiting: [String: [(Int64) -> Void]] = [:]             // main thread only
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()
    private let ttl: TimeInterval = 600

    func cached(_ path: String) -> Int64? {
        guard let c = cache[path], Date().timeIntervalSince(c.at) < ttl else { return nil }
        return c.bytes
    }

    func isPending(_ path: String) -> Bool { waiting[path] != nil }

    /// Computes sizes for `paths` that aren't cached. `stillNeeded` is checked before and during each walk.
    func request(_ paths: [String], stillNeeded: @escaping (String) -> Bool, done: @escaping (String, Int64) -> Void) {
        for p in paths where cached(p) == nil {
            if waiting[p] != nil { waiting[p]!.append { done(p, $0) }; continue }
            waiting[p] = [{ done(p, $0) }]
            queue.addOperation { [weak self] in
                var needed = true
                DispatchQueue.main.sync { needed = stillNeeded(p) }
                let size = needed ? FolderSizer.walk(p, stillNeeded: { stillNeededOffMain(p, stillNeeded) }) : nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    let cbs = self.waiting.removeValue(forKey: p) ?? []
                    guard let size else { return }           // abandoned: not cached, may be requested again later
                    self.cache[p] = (size, Date())
                    cbs.forEach { $0(size) }
                }
            }
        }
    }

    /// Drop cached sizes for `path` itself, everything under it, and its ancestors (their totals changed too).
    func invalidate(_ path: String) {
        let prefix = path.hasSuffix("/") ? path : path + "/"
        cache = cache.filter { k, _ in !(k == path || k.hasPrefix(prefix) || path.hasPrefix(k + "/")) }
    }

    private static func walk(_ root: String, stillNeeded: () -> Bool) -> Int64? {
        var total: Int64 = 0
        var stack = [root]
        var dirs = 0
        while let d = stack.popLast() {
            dirs += 1
            if dirs & 255 == 0 && !stillNeeded() { return nil }
            DirLister.enumerate(d) { name, isDir, isLink, _, _, size in
                if isDir && !isLink { stack.append((d == "/" ? "" : d) + "/" + String(decoding: name, as: UTF8.self)) }
                else { total += size }
            }
        }
        return total
    }
}

private func stillNeededOffMain(_ p: String, _ f: @escaping (String) -> Bool) -> Bool {
    var r = true
    DispatchQueue.main.sync { r = f(p) }
    return r
}
