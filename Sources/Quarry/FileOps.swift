import AppKit
import Core

/// File operations used by the explorer (and launcher): clipboard with real Cut, copy-path, terminal, zip, etc.
enum FileOps {
    // MARK: clipboard (Finder-compatible: file URLs on the general pasteboard)

    private static var cutChangeCount = -1
    private(set) static var cutPaths: Set<String> = []

    static func copy(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        cutChangeCount = cut ? pb.changeCount : -1
        cutPaths = cut ? Set(urls.map(\.path)) : []
    }

    static var clipboardURLs: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static var clipboardIsCut: Bool { NSPasteboard.general.changeCount == cutChangeCount }
    static func clearCut() { cutChangeCount = -1; cutPaths = [] }

    static func copyText(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func shellQuote(_ p: String) -> String { "'" + p.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: naming

    /// "name.txt" -> "name copy.txt" -> "name copy 2.txt" ...
    static func uniqueDestination(for name: String, in dir: URL, suffix: String = " copy") -> URL {
        let fm = FileManager.default
        var dest = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: dest.path) { return dest }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var i = 1
        repeat {
            let s = i == 1 ? "\(stem)\(suffix)" : "\(stem)\(suffix) \(i)"
            dest = dir.appendingPathComponent(ext.isEmpty ? s : "\(s).\(ext)")
            i += 1
        } while fm.fileExists(atPath: dest.path)
        return dest
    }

    static func uniqueNew(_ base: String, ext: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var i = 1
        while true {
            let n = i == 1 ? base : "\(base) \(i)"
            let u = dir.appendingPathComponent(ext.isEmpty ? n : "\(n).\(ext)")
            if !fm.fileExists(atPath: u.path) { return u }
            i += 1
        }
    }

    // MARK: transfer

    struct Transfer { let from: URL; let to: URL }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        return ka != nil && ka == kb
    }

    // MARK: external apps

    static func openInTerminal(_ dir: String) {
        let ws = NSWorkspace.shared
        let name = Config.shared.terminalApp
        let candidates = [name, "Terminal"]
        let url = candidates.lazy.compactMap { n -> URL? in
            if n.contains(".") && !n.hasSuffix(".app"), let u = ws.urlForApplication(withBundleIdentifier: n) { return u }
            for base in ["/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
                let p = "\(base)/\(n.hasSuffix(".app") ? n : n + ".app")"
                if FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
            }
            return nil
        }.first
        guard let app = url else { return }
        ws.open([URL(fileURLWithPath: dir, isDirectory: true)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Code editors that are installed, for "Open in …" menu items.
    static let editors: [(String, URL)] = {
        let ids = [("Visual Studio Code", "com.microsoft.VSCode"), ("Cursor", "com.todesktop.230313mzl4w4u92"),
                   ("Zed", "dev.zed.Zed"), ("Sublime Text", "com.sublimetext.4"), ("Xcode", "com.apple.dt.Xcode")]
        return ids.compactMap { n, id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (n, $0) } }
    }()

    /// URL schemes that open a file at a line: vscode://file/path:42
    static let editorURLScheme: [String: String] = ["Visual Studio Code": "vscode", "Cursor": "cursor"]

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func compress(_ urls: [URL], in dir: URL, completion: @escaping (URL?, String?) -> Void) {
        guard !urls.isEmpty else { return }
        let dest = urls.count == 1
            ? uniqueNew(urls[0].lastPathComponent, ext: "zip", in: dir)
            : uniqueNew("Archive", ext: "zip", in: dir)
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            if urls.count == 1 {
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, dest.path]
            } else {
                // stage into a temp folder so the zip has a flat layout
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Archive")
                try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                for u in urls { try? FileManager.default.linkItem(at: u, to: tmp.appendingPathComponent(u.lastPathComponent)) }
                for u in urls where !FileManager.default.fileExists(atPath: tmp.appendingPathComponent(u.lastPathComponent).path) {
                    try? FileManager.default.copyItem(at: u, to: tmp.appendingPathComponent(u.lastPathComponent))
                }
                p.arguments = ["-c", "-k", "--sequesterRsrc", tmp.path, dest.path]
            }
            let err = Pipe(); p.standardError = err
            do { try p.run(); p.waitUntilExit() } catch { DispatchQueue.main.async { completion(nil, error.localizedDescription) }; return }
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
            DispatchQueue.main.async { completion(p.terminationStatus == 0 ? dest : nil, p.terminationStatus == 0 ? nil : msg) }
        }
    }

    static func extract(_ url: URL, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            let dest = uniqueNew((url.lastPathComponent as NSString).deletingPathExtension, ext: "", in: url.deletingLastPathComponent())
            p.arguments = ["-x", "-k", url.path, dest.path]
            do { try p.run(); p.waitUntilExit() } catch { DispatchQueue.main.async { completion(error.localizedDescription) }; return }
            DispatchQueue.main.async { completion(p.terminationStatus == 0 ? nil : "Could not extract archive") }
        }
    }

    // MARK: sizes

    static func formatSize(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    /// Recursive size via getattrlistbulk (fast). Calls progress periodically on main.
    static func folderSize(_ path: String, cancelled: @escaping () -> Bool, progress: @escaping (Int64, Int, Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var total: Int64 = 0, count = 0
            var stack = [path]
            var last = CFAbsoluteTimeGetCurrent()
            while let d = stack.popLast(), !cancelled() {
                let base = d == "/" ? "" : d
                DirLister.enumerate(d) { name, isDir, isLink, _, _, size in
                    count += 1
                    if isDir && !isLink { stack.append(base + "/" + String(decoding: name, as: UTF8.self)) } else { total += size }
                }
                if CFAbsoluteTimeGetCurrent() - last > 0.1 {
                    last = CFAbsoluteTimeGetCurrent()
                    let t = total, c = count
                    DispatchQueue.main.async { progress(t, c, false) }
                }
            }
            let t = total, c = count
            DispatchQueue.main.async { progress(t, c, true) }
        }
    }
}

