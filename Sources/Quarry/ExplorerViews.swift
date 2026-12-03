import AppKit
import Quartz
import Core

struct FileItem {
    let name: String
    let path: String
    let isDir: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isLink: Bool
    let size: Int64
    let mtime: Int
    let kind: String
    let key: [UInt8]        // folded, for fast natural sort + filter
    var folder: String = "" // search results only
    var snippet: String = "" // content-search results: "L12: matching line"

    var isFolder: Bool { isDir && !isPackage }
    var url: URL { URL(fileURLWithPath: path, isDirectory: isFolder) }

    static func make(_ r: RawEntry, in dir: String) -> FileItem {
        let p = (dir == "/" ? "" : dir) + "/" + r.name
        var pkg = false
        if r.isDir, !Icons.ext(of: r.name).isEmpty { pkg = NSWorkspace.shared.isFilePackage(atPath: p) }
        return FileItem(name: r.name, path: p, isDir: r.isDir, isPackage: pkg, isHidden: r.isHidden, isLink: r.isSymlink,
                        size: r.size, mtime: r.mtime, kind: Icons.kind(name: r.name, isDir: r.isDir, isPackage: pkg),
                        key: Fold.foldBytes(r.name))
    }

    static func make(hit h: SearchHit) -> FileItem {
        let parent = (h.path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        var size: Int64 = 0
        if !h.isDir, let a = try? FileManager.default.attributesOfItem(atPath: h.path) { size = (a[.size] as? Int64) ?? 0 }
        return FileItem(name: h.name, path: h.path, isDir: h.isDir, isPackage: h.isPackage, isHidden: h.name.hasPrefix("."),
                        isLink: false, size: size, mtime: h.mtime, kind: Icons.kind(name: h.name, isDir: h.isDir, isPackage: h.isPackage),
                        key: Fold.foldBytes(h.name),
                        folder: parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent)
    }

    /// Natural order ("file2" < "file10") on folded bytes — far faster than localizedStandardCompare on big folders.
    static func natCompare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        @inline(__always) func dig(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        var i = 0, j = 0
        while i < a.count && j < b.count {
            let ca = a[i], cb = b[j]
            if dig(ca) && dig(cb) {
                var i2 = i; while i2 < a.count - 1 && a[i2] == 0x30 && dig(a[i2 + 1]) { i2 += 1 }
                var j2 = j; while j2 < b.count - 1 && b[j2] == 0x30 && dig(b[j2 + 1]) { j2 += 1 }
                var ie = i2; while ie < a.count && dig(a[ie]) { ie += 1 }
                var je = j2; while je < b.count && dig(b[je]) { je += 1 }
                if ie - i2 != je - j2 { return ie - i2 < je - j2 ? -1 : 1 }
                for k in 0..<(ie - i2) where a[i2 + k] != b[j2 + k] { return a[i2 + k] < b[j2 + k] ? -1 : 1 }
                i = ie; j = je; continue
            }
            if ca != cb { return ca < cb ? -1 : 1 }
            i += 1; j += 1
        }
        let ra = a.count - i, rb = b.count - j
        return ra == rb ? 0 : (ra < rb ? -1 : 1)
    }
}

// MARK: - File table

final class FileTableView: NSTableView {
    weak var ctrl: ExplorerWindowController?

    override func keyDown(with e: NSEvent) {
        if let c = ctrl, c.handleFileKey(e) { return }
        super.keyDown(with: e)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 {
            if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        } else { deselectAll(nil) }
        window?.makeFirstResponder(self)
        return ctrl?.contextMenu(forRow: row)
    }

    // Quick Look
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = ctrl; panel.delegate = ctrl }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }

    // Drag sources: copy or move anywhere (Finder, other apps, other windows)
    override func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .move, .generic]
    }
}

// MARK: - Sidebar

enum SidebarRow {
    case header(String)
    case item(title: String, path: String, icon: NSImage, pinned: Bool)
}

final class SidebarView: NSTableView {
    var menuProvider: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

// MARK: - Properties window (Windows-style "Properties")

final class InfoWindow: NSWindowController, NSWindowDelegate {
    private static var open: [InfoWindow] = []
    private var cancelled = false

    static func show(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        let w = InfoWindow(items)
        open.append(w)
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    private init(_ items: [FileItem]) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300), styleMask: [.titled, .closable, .resizable],
                           backing: .buffered, defer: false)
        win.title = items.count == 1 ? "\(items[0].name) Properties" : "\(items.count) items Properties"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        let grid = NSGridView()
        grid.rowSpacing = 8; grid.columnSpacing = 12
        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s); l.textColor = .secondaryLabelColor; l.alignment = .right; return l
        }
        func value(_ s: String) -> NSTextField {
            let v = NSTextField(wrappingLabelWithString: s); v.isSelectable = true; v.preferredMaxLayoutWidth = 320; return v
        }
        let sizeLabel = value("Calculating…")
        let first = items[0]
        let icon = NSImageView(image: Icons.icon(name: first.name, path: first.path, isDir: first.isDir, isPackage: first.isPackage))
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        grid.addRow(with: [icon, value(items.count == 1 ? first.name : "\(items.count) items")])
        if items.count == 1 {
            grid.addRow(with: [label("Kind:"), value(first.isLink ? "Alias / symbolic link" : first.kind)])
            grid.addRow(with: [label("Location:"), value((first.path as NSString).deletingLastPathComponent)])
            grid.addRow(with: [label("Path:"), value(first.path)])
            if first.isLink, let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: first.path) {
                grid.addRow(with: [label("Target:"), value(dest)])
            }
        }
        grid.addRow(with: [label("Size:"), sizeLabel])
        if items.count == 1, let a = try? FileManager.default.attributesOfItem(atPath: first.path) {
            let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .medium
            if let d = a[.creationDate] as? Date { grid.addRow(with: [label("Created:"), value(f.string(from: d))]) }
            if let d = a[.modificationDate] as? Date { grid.addRow(with: [label("Modified:"), value(f.string(from: d))]) }
            if let p = a[.posixPermissions] as? Int, let o = a[.ownerAccountName] as? String {
                grid.addRow(with: [label("Permissions:"), value(String(format: "%o", p) + "  (owner: \(o))")])
            }
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let cv = NSView()
        cv.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: cv.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: cv.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: cv.bottomAnchor, constant: -20),
        ])
        win.contentView = cv
        win.center()

        // sizes: files immediate, folders computed recursively in background
        var fileBytes: Int64 = 0
        var folders: [String] = []
        for i in items { if i.isDir && !i.isLink { folders.append(i.path) } else { fileBytes += i.size } }
        if folders.isEmpty {
            sizeLabel.stringValue = "\(FileOps.formatSize(fileBytes)) (\(fileBytes.formatted()) bytes)"
        } else {
            var partial = [Int64](repeating: 0, count: folders.count), counts = [Int](repeating: 0, count: folders.count)
            var doneCount = 0
            for (k, f) in folders.enumerated() {
                FileOps.folderSize(f, cancelled: { [weak self] in self?.cancelled ?? true }) { bytes, n, done in
                    partial[k] = bytes; counts[k] = n
                    if done { doneCount += 1 }
                    let total = fileBytes + partial.reduce(0, +)
                    let suffix = doneCount == folders.count ? "" : "  calculating…"
                    sizeLabel.stringValue = "\(FileOps.formatSize(total)) (\(total.formatted()) bytes) · \(counts.reduce(0, +).formatted()) items\(suffix)"
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        cancelled = true
        InfoWindow.open.removeAll { $0 === self }
    }
}
