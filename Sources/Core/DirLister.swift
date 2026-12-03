import Darwin
import Foundation

/// One directory entry as returned by the kernel.
public struct RawEntry {
    public var name: String
    public var isDir: Bool
    public var isSymlink: Bool
    public var isHidden: Bool      // UF_HIDDEN flag or dot-file
    public var mtime: Int          // seconds since 1970
    public var size: Int64         // data fork length (files only)
    public init(name: String, isDir: Bool, isSymlink: Bool, isHidden: Bool, mtime: Int, size: Int64) {
        self.name = name; self.isDir = isDir; self.isSymlink = isSymlink; self.isHidden = isHidden; self.mtime = mtime; self.size = size
    }
}

/// Directory enumeration via getattrlistbulk(2): one syscall returns hundreds of
/// entries *with* their attributes, so there is no per-file stat(). This is what
/// makes listing and indexing dramatically faster than FileManager / Finder.
public enum DirLister {
    private static let bufSize = 256 * 1024

    private static let tlsKey: pthread_key_t = {
        var k = pthread_key_t()
        pthread_key_create(&k) { ptr in free(ptr) }
        return k
    }()

    /// Thread-local scratch buffer (avoids malloc per directory while scanning in parallel).
    @inline(__always) private static func buffer() -> UnsafeMutableRawPointer {
        if let p = pthread_getspecific(tlsKey) { return p }
        let p = malloc(bufSize)!
        pthread_setspecific(tlsKey, p)
        return p
    }

    /// Calls `body` for each entry. Returns false if the directory could not be opened.
    /// `body` receives the name as raw UTF-8 bytes (not NUL-terminated) to avoid String allocation.
    @discardableResult
    public static func enumerate(_ path: String,
                                 _ body: (UnsafeBufferPointer<UInt8>, _ isDir: Bool, _ isLink: Bool,
                                          _ hidden: Bool, _ mtime: Int, _ size: Int64) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 { return false }
        defer { close(fd) }

        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(bitPattern: Int32(bitPattern: UInt32(ATTR_CMN_RETURNED_ATTRS))) |
            attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE) |
            attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FLAGS)
        al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let buf = buffer()
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if n <= 0 { break }
            var p = buf
            for _ in 0..<n {
                let len = Int(p.loadUnaligned(as: UInt32.self))
                var f = p + 4
                // attribute_set_t returned (5 x u32)
                f += 20
                // ATTR_CMN_NAME: attrreference_t { int32 offset; u32 length }
                let nameRefBase = f
                let nameOff = Int(f.loadUnaligned(as: Int32.self))
                let nameLen = Int(f.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                f += 8
                let objType = f.loadUnaligned(as: UInt32.self)
                f += 4
                let mtime = f.loadUnaligned(as: Int.self) // tv_sec
                f += 16
                let flags = f.loadUnaligned(as: UInt32.self)
                f += 4
                let size = f.loadUnaligned(as: Int64.self)

                let namePtr = (nameRefBase + nameOff).assumingMemoryBound(to: UInt8.self)
                let nl = max(0, nameLen - 1) // strip trailing NUL
                let isDir = objType == 2 /* VDIR */
                let isLink = objType == 5 /* VLNK */
                let hidden = (flags & UInt32(UF_HIDDEN)) != 0 || (nl > 0 && namePtr[0] == 0x2E)
                body(UnsafeBufferPointer(start: namePtr, count: nl), isDir, isLink, hidden, mtime, isDir ? 0 : size)
                p += len
            }
        }
        return true
    }

    /// Convenience: materialised listing (used by the explorer).
    public static func list(_ path: String) -> [RawEntry]? {
        var out: [RawEntry] = []
        out.reserveCapacity(64)
        let ok = enumerate(path) { name, isDir, isLink, hidden, mtime, size in
            out.append(RawEntry(name: String(decoding: name, as: UTF8.self), isDir: isDir, isSymlink: isLink,
                                isHidden: hidden, mtime: mtime, size: size))
        }
        return ok ? out : nil
    }
}
