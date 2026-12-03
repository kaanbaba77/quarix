import AppKit
import Core

/// A copy/move job with byte-level progress and cancel. Same-volume copies are APFS clones (instant),
/// same-volume moves are renames; cross-volume work goes through copyfile(3) with a progress callback.
final class TransferJob {
    enum Conflict { case replace, skip, keepBoth }
    let sources: [URL]
    let dest: URL
    let move: Bool
    let conflict: Conflict

    private let lock = NSLock()
    private var _cancelled = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }

    // progress (read on main via snapshot())
    private var totalBytes: Int64 = 0
    private var completedBytes: Int64 = 0
    private var currentBytes: Int64 = 0
    private var itemIndex = 0
    private var currentName = ""
    fileprivate func setCurrent(_ b: Int64) { lock.lock(); currentBytes = b; lock.unlock() }
    fileprivate func fileFinished(_ size: Int64) { lock.lock(); completedBytes += size; currentBytes = 0; lock.unlock() }

    struct Snapshot { let fraction: Double; let text: String }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let done = completedBytes + currentBytes
        let frac = totalBytes > 0 ? min(1, Double(done) / Double(totalBytes)) : Double(itemIndex) / Double(max(1, sources.count))
        let verb = move ? "Moving" : "Copying"
        let sizes = totalBytes > 0 ? " — \(FileOps.formatSize(done)) of \(FileOps.formatSize(totalBytes))" : ""
        return Snapshot(fraction: frac, text: "\(verb) “\(currentName)” (\(min(itemIndex + 1, sources.count)) of \(sources.count))\(sizes)")
    }

    init(sources: [URL], dest: URL, move: Bool, conflict: Conflict) {
        self.sources = sources; self.dest = dest; self.move = move; self.conflict = conflict
    }

    /// Items whose name already exists in `dest` (excluding copying a folder's item onto itself → that's a duplicate).
    static func conflicts(_ sources: [URL], dest: URL) -> [URL] {
        sources.filter { s in
            let target = dest.appendingPathComponent(s.lastPathComponent)
            return target.standardizedFileURL != s.standardizedFileURL && FileManager.default.fileExists(atPath: target.path)
        }
    }

    func run(completion: @escaping (_ done: [FileOps.Transfer], _ replaced: [(URL, URL)], _ errors: [String], _ cancelled: Bool) -> Void) {
        Thread.detachNewThread { [self] in
            let fm = FileManager.default
            var done: [FileOps.Transfer] = [], errors: [String] = [], replaced: [(URL, URL)] = []
            // sizes only matter when bytes actually move
            var needsBytes: [Bool] = []
            for s in sources {
                let crossVolume = !FileOps.sameVolume(s, dest)
                needsBytes.append(crossVolume)
            }
            var total: Int64 = 0
            for (i, s) in sources.enumerated() where needsBytes[i] { total += FileOps.sizeSync(s.path) }
            lock.lock(); totalBytes = total; lock.unlock()

            for (i, src) in sources.enumerated() {
                if cancelled { break }
                lock.lock(); itemIndex = i; currentName = src.lastPathComponent; lock.unlock()
                let destDir = dest.standardizedFileURL
                if destDir.path.hasPrefix(src.standardizedFileURL.path + "/") || destDir == src.standardizedFileURL {
                    errors.append("Can't put “\(src.lastPathComponent)” inside itself."); continue
                }
                if move && src.deletingLastPathComponent().standardizedFileURL == destDir { continue }
                var target = dest.appendingPathComponent(src.lastPathComponent)
                if target.standardizedFileURL == src.standardizedFileURL {
                    target = FileOps.uniqueDestination(for: src.lastPathComponent, in: dest)          // duplicate in place
                } else if fm.fileExists(atPath: target.path) {
                    switch conflict {
                    case .skip: continue
                    case .keepBoth: target = FileOps.uniqueDestination(for: src.lastPathComponent, in: dest)
                    case .replace:
                        var trashed: NSURL?
                        do { try fm.trashItem(at: target, resultingItemURL: &trashed); if let t = trashed as URL? { replaced.append((target, t)) } }
                        catch { errors.append("\(src.lastPathComponent): couldn't replace — \(error.localizedDescription)"); continue }
                    }
                }
                do {
                    if !needsBytes[i] {
                        if move { try fm.moveItem(at: src, to: target) } else { try fm.copyItem(at: src, to: target) }   // rename / APFS clone
                    } else {
                        let before = completedSnapshot()
                        try copyWithProgress(src, target)
                        if cancelled { try? fm.removeItem(at: target); break }
                        let size = FileOps.sizeSync(src.path)
                        lock.lock(); completedBytes = before + size; currentBytes = 0; lock.unlock()
                        if move { try fm.removeItem(at: src) }
                    }
                    done.append(FileOps.Transfer(from: src, to: target))
                } catch {
                    if cancelled { try? fm.removeItem(at: target); break }
                    errors.append("\(src.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let c = cancelled
            DispatchQueue.main.async { completion(done, replaced, errors, c) }
        }
    }

    private func completedSnapshot() -> Int64 { lock.lock(); defer { lock.unlock() }; return completedBytes }

    private func copyWithProgress(_ src: URL, _ dst: URL) throws {
        guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
        defer { copyfile_state_free(state) }
        let cb: copyfile_callback_t = { what, stage, state, srcPath, _, ctx in
            guard let ctx else { return Int32(COPYFILE_CONTINUE) }
            let job = Unmanaged<TransferJob>.fromOpaque(ctx).takeUnretainedValue()
            if job.cancelled { return Int32(COPYFILE_QUIT) }
            if what == Int32(COPYFILE_COPY_DATA) && stage == Int32(COPYFILE_PROGRESS) {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                job.setCurrent(Int64(copied))
            } else if what == Int32(COPYFILE_RECURSE_FILE) && stage == Int32(COPYFILE_FINISH), let srcPath {
                var st = stat()
                if lstat(srcPath, &st) == 0 { job.fileFinished(Int64(st.st_size)) }
            }
            return Int32(COPYFILE_CONTINUE)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(cb, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL)
        if copyfile(src.path, dst.path, state, flags) != 0 {
            if cancelled { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
        }
    }
}

extension FileOps {
    /// Recursive size, synchronous (getattrlistbulk walk). Used for progress totals.
    static func sizeSync(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return Int64(st.st_size) }
        var total: Int64 = 0
        var stack = [path]
        while let d = stack.popLast() {
            DirLister.enumerate(d) { name, isDir, isLink, _, _, size in
                if isDir && !isLink { stack.append(d + "/" + String(decoding: name, as: UTF8.self)) } else { total += size }
            }
        }
        return total
    }
}
