import AppKit
import QuickLookThumbnailing
import Core

/// Right-hand preview in the launcher: thumbnail (images, PDFs, videos…), first lines of text/code files,
/// item count for folders, version for apps, plus size / modified / location.
final class PreviewPane: NSView {
    private let image = NSImageView()
    private let textScroll = NSScrollView()
    private let textView = NSTextView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let grid = NSGridView()
    private var current: String?
    private var request: QLThumbnailGenerator.Request?
    private var textH: NSLayoutConstraint!
    private var imageH: NSLayoutConstraint!
    private static let textExts: Set<String> = Set(QueryParser.kinds["code"]! + ["txt", "md", "csv", "tsv", "log", "ini", "cfg", "conf",
                                                                                  "env", "xml", "plist", "gitignore", "dockerfile", "makefile", "srt"])
    private static let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 6
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        textView.textColor = .secondaryLabelColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textScroll.documentView = textView
        textScroll.drawsBackground = true
        textScroll.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.35)
        textScroll.hasVerticalScroller = false
        textScroll.wantsLayer = true
        textScroll.layer?.cornerRadius = 6
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.alignment = .center
        title.maximumNumberOfLines = 3
        title.lineBreakMode = .byTruncatingMiddle
        grid.rowSpacing = 4
        grid.columnSpacing = 8
        for v in [image, textScroll, title, grid] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            image.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.widthAnchor.constraint(equalTo: widthAnchor, constant: -40),
            { imageH = image.heightAnchor.constraint(equalToConstant: 150); return imageH }(),
            textScroll.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            textScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            { textH = textScroll.heightAnchor.constraint(equalToConstant: 160); return textH }(),
            title.topAnchor.constraint(equalTo: image.bottomAnchor, constant: 14),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setRows(_ rows: [(String, String)]) {
        // removeRow keeps the cell views around, so detach them explicitly
        while grid.numberOfRows > 0 {
            let row = grid.row(at: 0)
            for c in 0..<row.numberOfCells { row.cell(at: c).contentView?.removeFromSuperview() }
            grid.removeRow(at: 0)
        }
        for (k, v) in rows {
            let kl = NSTextField(labelWithString: k); kl.font = .systemFont(ofSize: 11); kl.textColor = .tertiaryLabelColor; kl.alignment = .right
            let vl = NSTextField(labelWithString: v); vl.font = .systemFont(ofSize: 11); vl.textColor = .secondaryLabelColor
            vl.lineBreakMode = .byTruncatingMiddle
            vl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [kl, vl])
        }
        if grid.numberOfColumns > 0 { grid.column(at: 0).xPlacement = .trailing }
    }

    private func showText(_ on: Bool) { textScroll.isHidden = !on; image.isHidden = on }

    func show(_ r: LResult?) {
        if let req = request { QLThumbnailGenerator.shared.cancel(req); request = nil }
        guard let r else { current = nil; isHidden = true; return }
        isHidden = false
        current = r.path ?? r.title
        title.stringValue = r.title
        showText(false)
        image.contentTintColor = nil
        textH.constant = 160; imageH.constant = 150
        switch r.kind {
        case .clip:
            guard let e = r.clip else { return }
            showClip(e)
            return
        case .header:
            isHidden = true
            return
        case .setting:
            guard let it = r.setting else { return }
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            image.image = SettingsIndex.icon(it)
            imageH.constant = 96
            setRows(it.isPane ? [("Opens", "System Settings › \(it.pane)")]
                              : [("Opens", "System Settings › \(it.pane)"), ("Section", it.title)])
            return
        case .window:
            guard let w = r.win else { return }
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            image.image = w.appPath.map { Icons.exact($0) } ?? Icons.app
            imageH.constant = 96
            var rows: [(String, String)] = [("App", w.appName)]
            if w.isAppEntry {
                rows.append(("Windows", "\(w.windowCount) on this desktop"))
                rows.append(("Tip", "Allow Accessibility to list windows"))
            } else {
                rows.append(("State", w.minimized ? "Minimized" : w.appHidden ? "App hidden" : w.onOtherDesktop ? "On another desktop" : "Open"))
                if w.frame.width > 0 { rows.append(("Size", "\(Int(w.frame.width)) × \(Int(w.frame.height))")) }
            }
            setRows(rows)
            return
        case .process:
            showProcess(r)
            return
        case .calc:
            image.image = Icons.symbol("equal.circle.fill", size: 64); image.contentTintColor = .systemOrange
            title.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
            setRows([("Expression", r.subtitle.components(separatedBy: " =").first ?? ""), ("", "↩ copies the result")])
            return
        case .web:
            image.image = Icons.symbol("globe", size: 64); image.contentTintColor = .systemBlue
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            setRows([("", "Opens in your default browser")])
            return
        case .command:
            image.image = Icons.symbol("command", size: 54); image.contentTintColor = .secondaryLabelColor
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            setRows(r.subtitle.isEmpty ? [] : [("", r.subtitle)])
            return
        default: break
        }
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        guard let path = r.path else { return }
        let isFolder = r.kind == .folder
        image.image = r.kind == .app || r.isPackage ? Icons.exact(path) : Icons.icon(name: r.title, path: path, isDir: isFolder, isPackage: false)
        let home = NSHomeDirectory()
        let parent = (path as NSString).deletingLastPathComponent
        let whereStr = parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let mod = (attrs?[.modificationDate] as? Date).map { Self.dateFmt.string(from: $0) } ?? "—"
        var rows: [(String, String)] = []
        let ext = Icons.ext(of: path)

        if r.kind == .app {
            let info = Bundle(path: path)?.infoDictionary
            let v = (info?["CFBundleShortVersionString"] as? String) ?? "—"
            rows = [("Kind", "Application"), ("Version", v), ("Where", whereStr)]
            if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == path }) { rows.append(("Status", "● Running")) }
        } else if isFolder {
            rows = [("Kind", "Folder"), ("Contains", "…"), ("Modified", mod), ("Where", whereStr)]
            let token = path
            DispatchQueue.global(qos: .userInitiated).async {
                let all = DirLister.list(path) ?? []
                let visible = all.filter { !$0.isHidden }.count
                DispatchQueue.main.async {
                    guard self.current == token else { return }
                    rows[1].1 = "\(visible.formatted()) item\(visible == 1 ? "" : "s")" + (all.count > visible ? " (+\(all.count - visible) hidden)" : "")
                    self.setRows(rows)
                }
            }
        } else {
            let size = (attrs?[.size] as? Int64) ?? 0
            rows = [("Kind", Icons.kind(name: r.title, isDir: false, isPackage: false)), ("Size", FileOps.formatSize(size)),
                    ("Modified", mod), ("Where", whereStr)]
            if let line = r.line, size < 16_000_000 {
                rows.insert(("Match", "line \(line)"), at: 1)
                loadText(path, aroundLine: line, highlight: r.needle)
            } else if Self.textExts.contains(ext) || (ext.isEmpty && size < 64_000) {
                if size < 4_000_000 { loadText(path) }
            } else {
                loadThumbnail(path)
            }
        }
        setRows(rows)
    }

    private static let clipDateFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .medium; f.doesRelativeDateFormatting = true; return f }()

    private func showClip(_ e: ClipEntry) {
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        var rows: [(String, String)] = []
        switch e.kind {
        case .text:
            title.stringValue = e.isURL ? "Link" : "Text"
            textH.constant = 190; imageH.constant = 186   // title sits under the (hidden) image
            let shown = e.text.count > 20_000 ? String(e.text.prefix(20_000)) + "\n…" : e.text
            textView.textStorage?.setAttributedString(NSAttributedString(string: shown, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.labelColor]))
            textView.scrollToBeginningOfDocument(nil)
            showText(true)
            let lines = e.text.split(separator: "\n", omittingEmptySubsequences: true).count
            rows.append(("Length", "\(e.text.count.formatted()) characters" + (lines > 1 ? ", \(lines) lines" : "")))
            let words = e.text.split { $0.isWhitespace }.count
            if words > 1 { rows.append(("Words", words.formatted())) }
            if e.rtf != nil { rows.append(("Format", "Rich text (⌥↩ pastes plain)")) }
        case .image:
            title.stringValue = "Image"
            imageH.constant = 180
            image.image = ClipboardHistory.shared.imageURL(e).flatMap { Icons.downsampled($0, maxPixels: 640) }
            rows.append(("Size", "\(e.width) × \(e.height)"))
        case .files:
            let ps = e.paths
            title.stringValue = ps.count == 1 ? (ps[0] as NSString).lastPathComponent : "\(ps.count) files"
            let p = ps.first ?? ""
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: p, isDirectory: &d)
            image.image = Icons.icon(name: (p as NSString).lastPathComponent, path: p, isDir: d.boolValue, isPackage: false)
            rows.append(("Where", (p as NSString).deletingLastPathComponent))
            if !FileManager.default.fileExists(atPath: p) { rows.append(("Status", "Moved or deleted")) }
        }
        rows.append(("Copied", Self.clipDateFmt.string(from: Date(timeIntervalSince1970: e.date))))
        if let a = e.app { rows.append(("From", a)) }
        if e.pinned { rows.append(("", "📌 Pinned (⇧⌘P)")) }
        setRows(rows)
    }

    private func showProcess(_ r: LResult) {
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        imageH.constant = 96
        var rows: [(String, String)] = []
        if let a = r.app {
            image.image = r.path.map { Icons.exact($0) } ?? Icons.app
            rows.append(("Kind", "App" + (a.isHidden ? " (hidden)" : "")))
            if let v = a.bundleURL.flatMap({ Bundle(url: $0) })?.infoDictionary?["CFBundleShortVersionString"] as? String { rows.append(("Version", v)) }
            if let s = r.size { rows.append(("Memory", FileOps.formatSize(s))) }
            if !r.badge.isEmpty { rows.append(("CPU", r.badge.replacingOccurrences(of: " CPU", with: ""))) }
            if let d = a.launchDate { rows.append(("Running for", Processes.formatUptime(Int(Date().timeIntervalSince(d))))) }
            rows.append(("Processes", r.subtitle.contains("processes") ? r.subtitle.components(separatedBy: "  ·  ").last!.replacingOccurrences(of: " processes", with: "") : "1"))
        } else if let p = r.proc {
            let server = LauncherController.isServer(p)
            image.image = Icons.symbol(server ? "network" : "gearshape", size: 56)
            image.contentTintColor = server ? .systemGreen : .secondaryLabelColor
            title.stringValue = server ? "\(p.name) · " + r.title : p.name
            if !p.ports.isEmpty {
                rows.append(("Ports", p.ports.map(String.init).joined(separator: ", ")))
                rows.append(("Reachable", p.exposed ? "From your network too" : "Only from this Mac"))
            }
            rows.append(("PID", "\(p.pid)"))
            rows.append(("CPU", String(format: "%.1f%%", p.cpu)))
            rows.append(("Memory", FileOps.formatSize(p.rssKB * 1024)))
            rows.append(("Running for", Processes.formatUptime(p.seconds)))
            if !p.cwd.isEmpty && p.cwd != "/" {
                let h = NSHomeDirectory()
                rows.append(("Folder", p.cwd.hasPrefix(h) ? "~" + p.cwd.dropFirst(h.count) : p.cwd))
            }
            rows.append(("Command", p.shortCommand))
        }
        setRows(rows)
    }

    /// First lines of a text file — or, for a content hit, the lines around the match with the phrase highlighted.
    private func loadText(_ path: String, aroundLine: Int? = nil, highlight: String? = nil) {
        let token = path
        DispatchQueue.global(qos: .userInitiated).async {
            guard let h = FileHandle(forReadingAtPath: path) else { return }
            let cap = aroundLine == nil ? 4096 : 16_000_000
            let data = (try? h.read(upToCount: cap)) ?? Data()
            try? h.close()
            guard !data.prefix(4096).contains(0), let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
            let all = s.split(separator: "\n", omittingEmptySubsequences: false)
            let start = max(0, (aroundLine ?? 1) - 4)
            let slice = all[min(start, all.count)..<min(all.count, start + 40)]
            let width = String(start + slice.count).count
            let text: String = aroundLine == nil ? slice.joined(separator: "\n")
                : slice.enumerated().map { i, l in
                    let n = String(start + i + 1); return String(repeating: " ", count: width - n.count) + n + "  " + l
                }.joined(separator: "\n")
            DispatchQueue.main.async {
                guard self.current == token else { return }
                let attr = NSMutableAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
                if let hl = highlight, !hl.isEmpty {
                    let ns = text as NSString
                    var r = ns.range(of: hl, options: .caseInsensitive)
                    while r.location != NSNotFound {
                        attr.addAttributes([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.45), .foregroundColor: NSColor.labelColor], range: r)
                        let next = r.location + r.length
                        r = ns.range(of: hl, options: .caseInsensitive, range: NSRange(location: next, length: ns.length - next))
                    }
                }
                self.textView.textStorage?.setAttributedString(attr)
                self.textView.scrollToBeginningOfDocument(nil)
                self.showText(true)
            }
        }
    }

    private func loadThumbnail(_ path: String) {
        let token = path
        let scale = window?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 260, height: 150),
                                               scale: scale, representationTypes: .thumbnail)
        request = req
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let rep else { return }
            let img = rep.nsImage
            DispatchQueue.main.async { if self.current == token { self.image.image = img } }
        }
    }
}
