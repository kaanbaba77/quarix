import AppKit
import UniformTypeIdentifiers
import ImageIO
import Core

/// Icon/kind caches. Finder fetches a per-file icon for every row; we fetch one per *type* (plus per-app),
/// which is the main reason listings here render instantly.
enum Icons {
    private static var byExt: [String: NSImage] = [:]
    private static var byPath: [String: NSImage] = [:]
    private static var kinds: [String: String] = [:]
    private static let lock = NSLock()
    static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)
    static let file: NSImage = NSWorkspace.shared.icon(for: .data)
    static let app: NSImage = NSWorkspace.shared.icon(for: .application)
    static let volume: NSImage = NSWorkspace.shared.icon(for: .volume)

    static func ext(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    /// Exact icon (apps, special folders); cached by path.
    static func exact(_ path: String) -> NSImage {
        lock.lock(); if let i = byPath[path] { lock.unlock(); return i }; lock.unlock()
        let i = NSWorkspace.shared.icon(forFile: path)
        lock.lock(); byPath[path] = i; lock.unlock()
        return i
    }

    static func cachedExact(_ path: String) -> NSImage? { lock.lock(); defer { lock.unlock() }; return byPath[path] }

    static func forType(ext e: String) -> NSImage {
        lock.lock(); if let i = byExt[e] { lock.unlock(); return i }; lock.unlock()
        let i = e.isEmpty ? file : (UTType(filenameExtension: e).map { NSWorkspace.shared.icon(for: $0) } ?? file)
        lock.lock(); byExt[e] = i; lock.unlock()
        return i
    }

    static func icon(name: String, path: String, isDir: Bool, isPackage: Bool) -> NSImage {
        if isPackage { return exact(path) }
        if isDir { return special[path].map { _ in exact(path) } ?? folder }
        return forType(ext: ext(of: name))
    }

    static func kind(name: String, isDir: Bool, isPackage: Bool) -> String {
        if isDir && !isPackage { return "Folder" }
        let e = ext(of: name)
        lock.lock(); if let k = kinds[e] { lock.unlock(); return k }; lock.unlock()
        let k: String
        if let f = friendlyKinds[e] { k = f }
        else if e.isEmpty { k = "Document" }
        else if let t = UTType(filenameExtension: e), let d = t.localizedDescription { k = d.prefix(1).uppercased() + d.dropFirst() }
        else { k = e.uppercased() + " File" }
        lock.lock(); kinds[e] = k; lock.unlock()
        return k
    }

    /// Short names for common types (UTType's descriptions can be long: "Office Open XML word processing document").
    static let friendlyKinds: [String: String] = [
        "doc": "Word 97 Document", "docx": "Word Document", "xls": "Excel 97 Workbook", "xlsx": "Excel Workbook", "xlsm": "Excel Macro Workbook",
        "ppt": "PowerPoint 97", "pptx": "PowerPoint Presentation", "pages": "Pages Document", "numbers": "Numbers Spreadsheet",
        "key": "Keynote Presentation", "pdf": "PDF Document", "txt": "Text Document", "rtf": "Rich Text Document", "md": "Markdown",
        "csv": "CSV File", "tsv": "TSV File", "json": "JSON File", "xml": "XML File", "yaml": "YAML File", "yml": "YAML File",
        "html": "HTML Document", "htm": "HTML Document", "css": "CSS Stylesheet", "js": "JavaScript", "ts": "TypeScript",
        "tsx": "TypeScript (JSX)", "jsx": "JavaScript (JSX)", "py": "Python Script", "ipynb": "Jupyter Notebook", "swift": "Swift Source",
        "c": "C Source", "h": "C Header", "cpp": "C++ Source", "hpp": "C++ Header", "m": "Objective-C Source", "rs": "Rust Source",
        "go": "Go Source", "java": "Java Source", "kt": "Kotlin Source", "rb": "Ruby Script", "sh": "Shell Script", "zsh": "Shell Script",
        "sql": "SQL File", "log": "Log File", "zip": "ZIP Archive", "tar": "TAR Archive", "gz": "GZip Archive", "tgz": "GZip Archive",
        "7z": "7-Zip Archive", "rar": "RAR Archive", "dmg": "Disk Image", "iso": "Disk Image", "pkg": "Installer Package",
        "png": "PNG Image", "jpg": "JPEG Image", "jpeg": "JPEG Image", "heic": "HEIC Image", "gif": "GIF Image", "webp": "WebP Image",
        "svg": "SVG Image", "tiff": "TIFF Image", "tif": "TIFF Image", "bmp": "Bitmap Image", "psd": "Photoshop Document", "ico": "Icon",
        "mp4": "MPEG-4 Video", "mov": "QuickTime Movie", "mkv": "Matroska Video", "avi": "AVI Video", "webm": "WebM Video",
        "mp3": "MP3 Audio", "wav": "WAV Audio", "m4a": "AAC Audio", "flac": "FLAC Audio", "aiff": "AIFF Audio",
        "app": "Application", "parquet": "Parquet Data", "gguf": "GGUF Model", "safetensors": "Model Weights", "pt": "PyTorch Model",
        "onnx": "ONNX Model", "npy": "NumPy Array", "pkl": "Pickle File", "db": "Database", "sqlite": "SQLite Database",
        "epub": "EPUB Book", "ttf": "TrueType Font", "otf": "OpenType Font", "toml": "TOML File", "ini": "Settings File",
        "env": "Environment File", "lock": "Lock File", "exe": "Windows Program", "blend": "Blender Project", "prproj": "Premiere Project",
    ]

    /// An image file decoded at a small size, instead of keeping a full-resolution bitmap for a tiny view.
    static func downsampled(_ url: URL, maxPixels: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
    }

    static let special: [String: Bool] = {
        let h = NSHomeDirectory()
        var d: [String: Bool] = [:]
        for p in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", "Library"] { d[h + "/" + p] = true }
        d[h] = true; d["/Applications"] = true; d["/System"] = true; d["/Users"] = true; d["/Library"] = true
        d[h + "/Library/Mobile Documents/com~apple~CloudDocs"] = true
        return d
    }()

    static func symbol(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
    }
}

/// All launchable applications, rescanned when /Applications changes.
final class AppCatalog {
    struct App { let name: String; let path: String; let fold: [UInt8]; let altFold: [UInt8]? }
    static let shared = AppCatalog()
    private(set) var apps: [App] = []
    private var sources: [DispatchSourceFileSystemObject] = []

    private var dirs: [String] {
        ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
         NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications",
         "/System/Cryptexes/App/System/Applications", "/Applications/Xcode.app/Contents/Applications"]
    }

    func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            var seen = Set<String>(), out: [App] = []
            func add(_ path: String) {
                let real = (path as NSString).resolvingSymlinksInPath
                guard seen.insert(real).inserted else { return }
                var name = FileManager.default.displayName(atPath: path)
                if name.hasSuffix(".app") { name.removeLast(4) }
                let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                out.append(App(name: name, path: path, fold: Fold.foldBytes(name),
                               altFold: file != name ? Fold.foldBytes(file) : nil))
            }
            for d in self.dirs {
                for e in DirLister.list(d) ?? [] {
                    let p = d + "/" + e.name
                    if e.name.hasSuffix(".app") { add(p) }
                    else if e.isDir && !e.isHidden && d == "/Applications" {   // one level of nesting, e.g. "Adobe X/X.app"
                        for s in DirLister.list(p) ?? [] where s.name.hasSuffix(".app") { add(p + "/" + s.name) }
                    }
                }
            }
            add("/System/Library/CoreServices/Finder.app")
            DispatchQueue.main.async { self.apps = out; self.watch() }
            for a in out { _ = Icons.exact(a.path) }   // pre-warm icons
        }
    }

    private func watch() {
        guard sources.isEmpty else { return }
        for d in ["/Applications", NSHomeDirectory() + "/Applications"] {
            let fd = open(d, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            s.setEventHandler { [weak self] in self?.load() }
            s.setCancelHandler { close(fd) }
            s.resume()
            sources.append(s)
        }
    }

    func search(_ q: [UInt8]) -> [(App, Int)] {
        var r: [(App, Int)] = []
        let typoPattern = q.count >= 4 ? ApproxPattern(q) : nil
        for a in apps {
            var s = Fuzzy.score(query: q, target: a.fold)
            if let alt = a.altFold, let s2 = Fuzzy.score(query: q, target: alt) { s = max(s ?? 0, s2) }
            if s == nil, let pat = typoPattern, let t = pat.typos(in: a.fold), t > 0 { s = 260 - t * 60 }   // "chorme" → Chrome
            if let s { r.append((a, s + Usage.shared.boost(a.path))) }
        }
        return r.sorted { $0.1 > $1.1 }
    }
}
