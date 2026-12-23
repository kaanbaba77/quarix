import AppKit
import Core

struct LResult {
    enum Kind { case app, file, folder, calc, web, command, clip, window, process, header, setting }
    var kind: Kind
    var title: String
    var subtitle: String
    var path: String?
    var isPackage = false
    var badge = ""
    var run: (() -> Void)?
    var line: Int?            // content hit in a text file
    var needle: String?       // phrase to highlight in the preview
    var stayOpen = false      // running it doesn't close the launcher
    var size: Int64?          // files only (shown in the Size column)
    var clip: ClipEntry?      // clipboard-history entry
    var win: WinInfo?         // open window (Windows tab)
    var proc: ProcInfo?       // process / server (Processes tab)
    var app: NSRunningApplication?   // running app (Processes tab)
    var setting: SettingsItem?       // System Settings pane or topic
}

final class LauncherPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, keyHandler?(e) == true { return }
        super.sendEvent(e)
    }
}

private final class ResultRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 8, dy: 1)
        NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }
}

final class ResultTable: NSTableView {
    var menuProvider: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard r >= 0 else { return nil }
        selectRowIndexes([r], byExtendingSelection: false)
        return menuProvider?(r)
    }
}

private final class ResultCell: NSTableCellView {
    let icon = NSImageView(), title = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: ""),
        badge = NSTextField(labelWithString: ""), size = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [icon, title, sub, badge, size] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        size.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        size.textColor = .tertiaryLabelColor
        size.alignment = .right
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 15, weight: .regular)
        title.lineBreakMode = .byTruncatingTail
        sub.font = .systemFont(ofSize: 11.5)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingMiddle
        badge.font = .systemFont(ofSize: 11, weight: .medium)
        badge.textColor = .tertiaryLabelColor
        badge.alignment = .right
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30), icon.heightAnchor.constraint(equalToConstant: 30),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            title.trailingAnchor.constraint(lessThanOrEqualTo: size.leadingAnchor, constant: -10),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 0),
            sub.trailingAnchor.constraint(lessThanOrEqualTo: size.leadingAnchor, constant: -10),
            size.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -12),
            size.centerYAnchor.constraint(equalTo: centerYAnchor),
            size.widthAnchor.constraint(equalToConstant: 62),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let sel = backgroundStyle == .emphasized
            title.textColor = sel ? .white : .labelColor
            sub.textColor = sel ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor
            badge.textColor = sel ? NSColor.white.withAlphaComponent(0.75) : .tertiaryLabelColor
            size.textColor = sel ? NSColor.white.withAlphaComponent(0.75) : .tertiaryLabelColor
        }
    }
}

final class LauncherController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    let panel: LauncherPanel
    let field = NSTextField()
    let chips = NSTextField(labelWithString: "")
    let table = ResultTable()
    private let scroll = NSScrollView()
    private let divider = NSBox()
    private let vDivider = NSBox()
    private let footerSep = NSBox()
    let footer = NSTextField(labelWithString: "")
    private let preview = PreviewPane()
    var results: [LResult] = []
    private var index: FileIndex { AppDelegate.shared.index }
    private let searchQueue = DispatchQueue(label: "launcher.search", qos: .userInteractive)
    private let genLock = NSLock()
    private var _gen = 0
    private var gen: Int { genLock.lock(); defer { genLock.unlock() }; return _gen }
    var menuOpen = false
    enum Mode: Int, CaseIterable { case search, windows, processes, clipboard }
    private(set) var mode = Mode.search
    var windowsCache: [WinInfo] = []
    var procCache: [ProcInfo] = []
    var procLoading = false, winLoading = false
    var liveTimer: Timer?
    private let modeBar = NSStackView()
    private var modeButtons: [NSButton] = []
    private let mag = NSImageView(image: Icons.symbol("magnifyingglass", size: 20, weight: .medium))

    private let fieldH: CGFloat = 60, rowH: CGFloat = 46, headerH: CGFloat = 26, maxRows = 9, footerH: CGFloat = 28
    private let previewW: CGFloat = 320, previewMinH: CGFloat = 330
    private var showPreview: Bool { Config.shared.launcherPreview }
    private var width: CGFloat { showPreview ? 900 : 740 }
    static let hints = "↩ open   ⌘↩ Explorer   ⌘K actions   ⌘C copy path   ⇥ browse"
    var currentHints: String { mode.hints }

    override init() {
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 60),
                              styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.animationBehavior = .none
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }

        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.maskImage = LauncherController.roundedMask(radius: 16)
        panel.contentView = bg

        mag.contentTintColor = .secondaryLabelColor

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 24, weight: .light)
        field.placeholderString = "Search apps, files, folders, or calculate…"
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true

        chips.font = .systemFont(ofSize: 11.5, weight: .medium)
        chips.textColor = .controlAccentColor
        chips.alignment = .right
        chips.setContentHuggingPriority(.required, for: .horizontal)
        chips.setContentCompressionResistancePriority(.required, for: .horizontal)

        divider.boxType = .separator
        vDivider.boxType = .custom          // a .separator box hugs to 1pt tall and would shrink the panel
        vDivider.borderWidth = 0
        vDivider.fillColor = .separatorColor
        footerSep.boxType = .separator

        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.rowHeight = rowH
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.refusesFirstResponder = true
        table.menuProvider = { [weak self] r in self?.actionsMenu(for: r) }
        table.floatsGroupRows = false
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        scroll.automaticallyAdjustsContentInsets = false

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.stringValue = Self.hints
        // tabs: Search · Windows · Processes · Clipboard (click, or ⌃⇥ / ⌃⇧⇥)
        modeBar.spacing = 14
        let tabHint = NSTextField(labelWithString: "⌃⇥")
        tabHint.font = .systemFont(ofSize: 10.5); tabHint.textColor = .quaternaryLabelColor
        modeBar.addArrangedSubview(tabHint)
        for m in Mode.allCases {
            let b = NSButton(title: m.title, target: self, action: #selector(modeTabClicked(_:)))
            b.tag = m.rawValue
            b.isBordered = false
            b.toolTip = m.tip
            modeBar.addArrangedSubview(b)
            modeButtons.append(b)
        }
        modeBar.setContentHuggingPriority(.required, for: .horizontal)
        modeBar.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateModeBar()

        for v in [mag, field, chips, divider, scroll, vDivider, preview, footerSep, footer, modeBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false; bg.addSubview(v)
        }
        let listTrailing = scroll.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: showPreview ? -previewW : 0)
        listTrailingConstraint = listTrailing
        NSLayoutConstraint.activate([
            mag.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 22),
            mag.centerYAnchor.constraint(equalTo: bg.topAnchor, constant: fieldH / 2),
            field.leadingAnchor.constraint(equalTo: mag.trailingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: chips.leadingAnchor, constant: -10),
            field.centerYAnchor.constraint(equalTo: mag.centerYAnchor),
            chips.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20),
            chips.centerYAnchor.constraint(equalTo: mag.centerYAnchor),
            divider.topAnchor.constraint(equalTo: bg.topAnchor, constant: fieldH),
            divider.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            listTrailing,
            scroll.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -footerH),
            vDivider.leadingAnchor.constraint(equalTo: scroll.trailingAnchor),
            vDivider.topAnchor.constraint(equalTo: divider.bottomAnchor),
            vDivider.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            vDivider.widthAnchor.constraint(equalToConstant: 1),
            preview.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor),
            preview.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            preview.topAnchor.constraint(equalTo: divider.bottomAnchor),
            preview.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            footerSep.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            footerSep.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: modeBar.leadingAnchor, constant: -16),
            footer.centerYAnchor.constraint(equalTo: bg.bottomAnchor, constant: -footerH / 2),
            modeBar.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -18),
            modeBar.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
    }

    private var listTrailingConstraint: NSLayoutConstraint?

    static func roundedMask(radius r: CGFloat) -> NSImage {
        let s = NSSize(width: r * 2 + 1, height: r * 2 + 1)
        let img = NSImage(size: s, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    // MARK: show / hide

    var isVisible: Bool { panel.isVisible }

    func toggle() { panel.isVisible && panel.isKeyWindow && mode == .search ? hide() : show() }

    func toggleClipboard() { toggleMode(.clipboard) }

    /// Open the launcher on a tab (Windows, Processes, Clipboard), or close it if that tab is already showing.
    func toggleMode(_ m: Mode) {
        if panel.isVisible && panel.isKeyWindow && mode == m { hide(); return }
        show(query: "", mode: m)
    }

    @objc private func modeTabClicked(_ b: NSButton) {
        guard let m = Mode(rawValue: b.tag) else { return }
        setMode(m); runQuery("")
        panel.makeFirstResponder(field)
    }

    func cycleMode(_ d: Int) {
        let n = Mode.allCases.count
        setMode(Mode(rawValue: (mode.rawValue + d + n) % n)!)
        runQuery("")
    }

    private func updateModeBar() {
        for b in modeButtons {
            let on = b.tag == mode.rawValue
            b.attributedTitle = NSAttributedString(string: Mode(rawValue: b.tag)!.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: on ? .semibold : .regular),
                .foregroundColor: on ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor])
        }
    }

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        field.stringValue = ""
        mag.image = Icons.symbol(m.symbol, size: 20, weight: .medium)
        field.placeholderString = m.placeholder
        footer.stringValue = currentHints
        chips.stringValue = ""
        updateModeBar()
        modeDidChange()
    }

    func show(query: String? = nil, mode m: Mode = .search) {
        setMode(m)
        if m != .search { modeDidChange() }      // refresh windows / processes every time the panel opens
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        listTrailingConstraint?.constant = showPreview ? -previewW : 0
        topLeft = NSPoint(x: vf.midX - width / 2, y: vf.maxY - vf.height * 0.2)
        layoutPanel()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        if let query {
            field.stringValue = query
            field.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)   // cursor at the end, ready to keep typing
            runQuery(query)
        }
        else if field.stringValue.isEmpty { runQuery("") }
    }

    func hide() {
        panel.orderOut(nil)
        stopLiveRefresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.panel.isVisible == false { Memory.release() } }
    }

    func windowDidResignKey(_ notification: Notification) { if !menuOpen { hide() } }

    private var topLeft = NSPoint.zero

    func layoutPanel() {
        let rows = min(results.count, maxRows)
        let contentH = results.reduce(CGFloat(0)) { $0 + ($1.kind == .header ? headerH : rowH) }
        var listH = min(contentH, CGFloat(maxRows) * rowH) + 12
        if showPreview && rows > 0 { listH = max(listH, previewMinH) }
        let h = rows == 0 ? fieldH : fieldH + 1 + listH + footerH
        for v in [divider, footer, footerSep, scroll, modeBar] as [NSView] { v.isHidden = rows == 0 }
        vDivider.isHidden = rows == 0 || !showPreview
        if rows == 0 || !showPreview { preview.isHidden = true }
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - h, width: width, height: h), display: true, animate: false)
    }

    // MARK: query

    func controlTextDidChange(_ obj: Notification) { runQuery(field.stringValue) }

    func runQuery(_ q: String) {
        genLock.lock(); _gen += 1; let g = _gen; genLock.unlock()
        let query = q.trimmingCharacters(in: .whitespaces)
        if mode == .clipboard { chips.stringValue = ""; apply(clipResults(query)); return }
        if mode == .windows || mode == .processes { chips.stringValue = ""; applyModeResults(query); return }
        if query.isEmpty { chips.stringValue = ""; apply(recents()); return }
        let pq = QueryParser.parse(query)
        if let phrase = pq.content {
            chips.stringValue = "⏷ " + pq.chips.joined(separator: "  ·  ")
            apply([LResult(kind: .command, title: "Searching inside files for “\(phrase)”…", subtitle: "Text & code files, plus Spotlight for PDFs and documents",
                           badge: "", run: nil, stayOpen: true)])
            // wait for a typing pause, then scan
            searchQueue.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, g == self.gen else { return }
                let r = self.contentResults(pq, phrase: phrase, g)
                DispatchQueue.main.async {
                    guard g == self.gen else { return }
                    self.apply(r.isEmpty ? [LResult(kind: .command, title: "No files contain “\(phrase)”", subtitle: "Tip: filters narrow it down, e.g. \"\(phrase)\" kind:code in:~/Desktop",
                                                    badge: "", stayOpen: true)] : r)
                }
            }
            return
        }
        searchQueue.async { [weak self] in
            guard let self else { return }
            let (r, c) = self.compute(query, g)
            DispatchQueue.main.async {
                guard g == self.gen else { return }
                self.chips.stringValue = c.isEmpty ? "" : "⏷ " + c.joined(separator: "  ·  ")
                self.apply(r)
            }
        }
    }

    func apply(_ r: [LResult], select want: Int = 0) {
        results = r
        table.reloadData()
        layoutPanel()
        if let i = firstSelectable(from: min(max(0, want), max(0, r.count - 1))) {
            table.selectRowIndexes([i], byExtendingSelection: false)
            table.scrollRowToVisible(i == firstSelectable(from: 0) ? 0 : i)
        }
        updatePreview()
    }

    func updatePreview() {
        guard showPreview, !results.isEmpty else { preview.show(nil); return }
        let r = table.selectedRow
        preview.show(r >= 0 && r < results.count ? results[r] : nil)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }

    func firstSelectable(from i: Int, step: Int = 1) -> Int? {
        var j = i
        while j >= 0 && j < results.count { if results[j].kind != .header { return j }; j += step }
        return nil
    }

    var selectedRow: Int { table.selectedRow }

    func select(row i: Int) {
        guard i >= 0, i < results.count else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { row < results.count && results[row].kind == .header }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row < results.count && results[row].kind != .header }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row < results.count && results[row].kind == .header ? headerH : rowH }

    // MARK: clipboard history

    private static let relFmt: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f }()

    private func clipResults(_ q: String) -> [LResult] {
        let hist = ClipboardHistory.shared
        if !Config.shared.clipboardHistory {
            return [LResult(kind: .command, title: "Clipboard history is off", subtitle: "Turn on clipboardHistory in Settings", badge: "", stayOpen: true)]
        }
        let found = hist.search(q).prefix(300)
        if found.isEmpty {
            return [LResult(kind: .command, title: q.isEmpty ? "Nothing copied yet" : "No clipboard items match “\(q)”",
                            subtitle: q.isEmpty ? "Copy some text, an image or files and it shows up here" : "", badge: "", stayOpen: true)]
        }
        return found.map { e in
            var title: String, sub: String
            let age = Date().timeIntervalSince1970 - e.date
            let when = age < 10 ? "just now" : Self.relFmt.localizedString(for: Date(timeIntervalSince1970: min(e.date, Date().timeIntervalSince1970)), relativeTo: Date())
            switch e.kind {
            case .text:
                let lines = e.text.split(separator: "\n", omittingEmptySubsequences: true)
                title = (lines.first.map(String.init) ?? e.text).trimmingCharacters(in: .whitespaces)
                if title.count > 300 { title = String(title.prefix(300)) }
                let n = e.text.count
                sub = (lines.count > 1 ? "\(lines.count) lines · " : "") + "\(n.formatted()) character\(n == 1 ? "" : "s")"
            case .image:
                title = "Image  \(e.width) × \(e.height)"
                sub = "Image"
            case .files:
                let ps = e.paths
                title = ps.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                sub = ps.count == 1 ? abbreviate((ps[0] as NSString).deletingLastPathComponent) : "\(ps.count) files"
            }
            sub += " · " + when + (e.app.map { " · " + $0 } ?? "")
            return LResult(kind: .clip, title: title, subtitle: sub, badge: e.pinned ? "📌" : "", clip: e)
        }
    }

    private func useClip(_ e: ClipEntry, paste: Bool, plain: Bool) {
        hide()
        ClipboardHistory.shared.use(e, paste: paste, plainText: plain)
    }

    private func refreshClips(keep row: Int) {
        apply(clipResults(field.stringValue.trimmingCharacters(in: .whitespaces)))
        if !results.isEmpty { let r = min(row, results.count - 1); table.selectRowIndexes([r], byExtendingSelection: false); table.scrollRowToVisible(r) }
    }

    private func recents() -> [LResult] {
        Usage.shared.recent(maxRows).map { fileResult(path: $0) }
    }

    private func fileResult(path: String, isDir: Bool? = nil, isPackage: Bool? = nil) -> LResult {
        let name = (path as NSString).lastPathComponent
        var dir: ObjCBool = false
        let d: Bool
        if let isDir { d = isDir } else { FileManager.default.fileExists(atPath: path, isDirectory: &dir); d = dir.boolValue }
        let pkg = isPackage ?? (d && NSWorkspace.shared.isFilePackage(atPath: path))
        let parent = (path as NSString).deletingLastPathComponent
        if name.hasSuffix(".app") && pkg {
            return LResult(kind: .app, title: String(name.dropLast(4)), subtitle: abbreviate(parent), path: path, isPackage: true, badge: "Application")
        }
        let ext = Icons.ext(of: name)
        var r = LResult(kind: d && !pkg ? .folder : .file, title: name, subtitle: abbreviate(parent), path: path,
                        isPackage: pkg, badge: d && !pkg ? "Folder" : (ext.isEmpty ? "File" : ext.uppercased()))
        if !d { var st = stat(); if lstat(path, &st) == 0 { r.size = Int64(st.st_size) } }
        return r
    }

    private func appResults(_ fq: [UInt8], limit: Int) -> [(LResult, Int)] {
        AppCatalog.shared.search(fq).prefix(limit).map { a, s in
            (LResult(kind: .app, title: a.name, subtitle: abbreviate((a.path as NSString).deletingLastPathComponent),
                     path: a.path, isPackage: true, badge: "Application"), s)
        }
    }

    private func compute(_ q: String, _ g: Int) -> ([LResult], [String]) {
        // path browsing: "~/Dow", "/usr/lo"
        if q.hasPrefix("/") || q.hasPrefix("~") { return (browse(q), []) }

        let pq = QueryParser.parse(q)
        if pq.hasFilters {
            // structured search: files only, newest first when there's no text
            let onlyApps = pq.filter.exts.count == 1 && pq.filter.exts[0] == Array("app".utf8)
            if onlyApps && pq.filter.scope == nil && pq.filter.pathContains.isEmpty {
                let fq = Fold.foldBytes(pq.text)
                let apps = pq.text.isEmpty ? AppCatalog.shared.apps.sorted { $0.name < $1.name }.map { a in
                    LResult(kind: .app, title: a.name, subtitle: abbreviate((a.path as NSString).deletingLastPathComponent),
                            path: a.path, isPackage: true, badge: "Application") } : appResults(fq, limit: 60).map(\.0)
                return (apps, pq.chips)
            }
            let hits = index.search(text: pq.text, filter: pq.filter, limit: 80, isCancelled: { [weak self] in self?.gen != g })
            if gen != g { return ([], pq.chips) }
            var files = hits.map { h -> (LResult, Int) in
                var r = fileResult(path: h.path, isDir: h.isDir, isPackage: h.isPackage)
                if h.fuzzy { r.badge = "≈ " + r.badge }
                return (r, h.score + Usage.shared.boost(h.path))
            }
            if !pq.text.isEmpty { files.sort { $0.1 > $1.1 } }
            return (files.map(\.0), pq.chips)
        }

        var out: [LResult] = []
        if let v = Calculator.evaluate(q) {
            let s = Calculator.format(v)
            out.append(LResult(kind: .calc, title: s, subtitle: "\(q) =  ·  ↩ copies the result", badge: "Calculator", run: {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
            }))
        }
        let fq = Fold.foldBytes(q)
        var strong: [LResult] = [], weak: [LResult] = []
        var shownApps = Set<String>()
        var scored = appResults(fq, limit: 10)
        for (r, _) in scored { if let p = r.path { shownApps.insert(p) } }
        for c in commands() {
            if let s = Fuzzy.score(query: fq, target: Fold.foldBytes(c.title)) { scored.append((c, s - 50)) }
        }
        // System Settings panes and topics ("bluetooth", "dark mode", "full disk access"…); apps win ties
        for (it, sc) in SettingsCatalog.search(SettingsIndex.items, q, limit: 4) { scored.append((SettingsIndex.result(it), sc - 20)) }
        scored.sort { $0.1 > $1.1 }
        for (r, s) in scored { if s >= 500 && strong.count < 6 { strong.append(r) } else if weak.count < 3 { weak.append(r) } }

        let hits = index.search(q, limit: 60, isCancelled: { [weak self] in self?.gen != g })
        if gen != g { return ([], []) }
        var files: [(LResult, Int)] = []
        for h in hits where !shownApps.contains(h.path) {
            var r = fileResult(path: h.path, isDir: h.isDir, isPackage: h.isPackage)
            if h.fuzzy { r.badge = "≈ " + r.badge }
            files.append((r, h.score + Usage.shared.boost(h.path)))
        }
        files.sort { $0.1 > $1.1 }
        out += strong
        out += files.prefix(40).map { $0.0 }
        out += weak
        if q.count >= 3 {
            out.append(LResult(kind: .command, title: "Search inside files for “\(q)”", subtitle: "Tip: start with a quote — \"\(q)", badge: "Content",
                               run: { [weak self] in self?.setQuery("\"" + q + "\"") }, stayOpen: true))
        }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        out.append(LResult(kind: .web, title: "Search the web for “\(q)”", subtitle: "Google", badge: "Web", run: {
            if let u = URL(string: "https://www.google.com/search?q=\(enc)") { NSWorkspace.shared.open(u) }
        }))
        return (out, [])
    }

    private func contentResults(_ pq: ParsedQuery, phrase: String, _ g: Int) -> [LResult] {
        let cancelled: () -> Bool = { [weak self] in self?.gen != g }
        let files = index.contentCandidates(filter: pq.filter, defaultExts: ContentSearch.textExts)
        let scope = pq.filter.scope ?? NSHomeDirectory()
        let accept = LauncherController.contentAcceptor(pq.filter)
        let hits = ContentSearch.search(phrase: phrase, textFiles: files, scope: scope, limit: 60, accept: accept, isCancelled: cancelled)
        if cancelled() { return [] }
        return hits.map { h in
            var r = fileResult(path: h.path, isDir: false, isPackage: false)
            if let line = h.line, let snip = h.snippet {
                r.subtitle = "L\(line)  ·  \(snip)"
                r.line = line
            } else {
                r.subtitle = "matched by Spotlight  ·  " + r.subtitle
            }
            r.needle = phrase
            return r
        }
    }

    /// Path checks for Spotlight results: skip excluded/hidden folders, apply ext/scope/folder filters.
    static func contentAcceptor(_ f: SearchFilter) -> (String) -> Bool {
        let c = Config.shared
        let excludedNames = Set(c.excludeNames)
        let excludedPaths = c.excludePaths.map(Config.expand)
        let exts = Set(f.exts.map { String(decoding: $0, as: UTF8.self) })
        let frags = f.pathContains.map { String(decoding: $0, as: UTF8.self) }
        return { p in
            if let s = f.scope, !p.hasPrefix(s.hasSuffix("/") ? s : s + "/") { return false }
            if excludedPaths.contains(where: { p.hasPrefix($0 + "/") }) { return false }
            let comps = p.split(separator: "/").dropLast()
            if comps.contains(where: { $0.hasPrefix(".") || excludedNames.contains(String($0)) || $0.hasSuffix(".app") }) { return false }
            if !exts.isEmpty && !exts.contains((p as NSString).pathExtension.lowercased()) { return false }
            if !frags.isEmpty {
                let folded = Fold.foldString((p as NSString).deletingLastPathComponent)
                if !frags.allSatisfy({ folded.contains($0) }) { return false }
            }
            return true
        }
    }

    private func browse(_ q: String) -> [LResult] {
        let expanded = (q as NSString).expandingTildeInPath
        let dir: String, prefix: String
        if q.hasSuffix("/") || q == "~" { dir = expanded; prefix = "" }
        else { dir = (expanded as NSString).deletingLastPathComponent; prefix = (expanded as NSString).lastPathComponent }
        let fp = Fold.foldString(prefix)
        let showHidden = prefix.hasPrefix(".")
        let items = (DirLister.list(dir) ?? []).filter {
            (showHidden || !$0.isHidden) && (fp.isEmpty || Fold.foldString($0.name).hasPrefix(fp))
        }.sorted { a, b in a.isDir != b.isDir ? a.isDir : a.name.localizedStandardCompare(b.name) == .orderedAscending }
        let base = dir == "/" ? "" : dir
        var r = items.prefix(60).map { e -> LResult in
            let p = base + "/" + e.name
            return fileResult(path: p, isDir: e.isDir, isPackage: e.isDir && !Icons.ext(of: e.name).isEmpty && NSWorkspace.shared.isFilePackage(atPath: p))
        }
        if fp.isEmpty && FileManager.default.fileExists(atPath: dir) {
            var me = fileResult(path: dir, isDir: true, isPackage: false)
            me.title = "Open “\((dir as NSString).lastPathComponent)”"
            r.insert(me, at: 0)
        }
        return r
    }

    private func commands() -> [LResult] {
        let d = AppDelegate.shared!
        return [
            LResult(kind: .command, title: "Explorer — New Window", subtitle: "Fast file explorer", badge: "Command", run: { d.newExplorer(nil) }),
            LResult(kind: .command, title: "Clipboard History", subtitle: "Everything you copied: text, images, files  (\(AppDelegate.prettyHotkey(Config.shared.clipboardHotkey)))",
                    badge: "Command", run: { [weak self] in self?.setMode(.clipboard); self?.runQuery("") }, stayOpen: true),
            LResult(kind: .command, title: "Switch Window", subtitle: "All open windows, most recent first", badge: "Command",
                    run: { [weak self] in self?.setMode(.windows); self?.runQuery("") }, stayOpen: true),
            LResult(kind: .command, title: "Processes and Ports", subtitle: "Local servers (localhost ports), apps and processes — stop any of them", badge: "Command",
                    run: { [weak self] in self?.setMode(.processes); self?.runQuery("") }, stayOpen: true),
            LResult(kind: .command, title: "Reindex Files", subtitle: "Rescan all indexed folders", badge: "Command", run: { d.reindex(nil) }),
            LResult(kind: .command, title: "\(AppInfo.name) Setup", subtitle: "Permissions, ⌘Space, launch at login", badge: "Command", run: { d.showSetup(nil) }),
            LResult(kind: .command, title: "\(AppInfo.name) Settings", subtitle: Config.url.path, badge: "Command", run: { d.openSettings(nil) }),
            LResult(kind: .command, title: "Empty Trash", subtitle: "Permanently erase items in the Trash", badge: "Command", run: { TrashOps.emptyTrash() }),
            LResult(kind: .command, title: "Lock Screen", subtitle: "", badge: "Command", run: { LauncherController.lockScreen() }),
            LResult(kind: .command, title: "Sleep", subtitle: "Put the Mac to sleep", badge: "Command", run: { LauncherController.run("/usr/bin/pmset", ["sleepnow"]) }),
            LResult(kind: .command, title: "Quit \(AppInfo.name)", subtitle: "Stops search and the Explorer until you open \(AppInfo.name) again", badge: "Command",
                    run: { AppDelegate.shared.quitCompletely(nil) }),
        ]
    }

    private static func run(_ exe: String, _ args: [String]) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        try? p.run()
    }

    private static func lockScreen() {
        // Same as ⌃⌘Q (no Accessibility permission needed); falls back to display sleep.
        typealias Fn = @convention(c) () -> Int32
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            _ = unsafeBitCast(sym, to: Fn.self)()
        } else {
            run("/usr/bin/pmset", ["displaysleepnow"])
        }
    }

    func abbreviate(_ p: String) -> String {
        let h = NSHomeDirectory()
        return p == h ? "~" : p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ResultRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: .init("r"), owner: nil) as? ResultCell) ?? {
            let c = ResultCell(); c.identifier = .init("r"); return c
        }()
        let r = results[row]
        if r.kind == .header { return headerCell(tableView, r) }
        cell.title.stringValue = r.title
        cell.sub.stringValue = r.subtitle
        cell.sub.isHidden = r.subtitle.isEmpty
        cell.sub.lineBreakMode = r.line != nil ? .byTruncatingTail : .byTruncatingMiddle
        cell.size.stringValue = r.size.map(FileOps.formatSize) ?? ""
        let quick = row < 9 && (mode == .search || mode == .clipboard) ? "⌘\(row + 1)  " : ""
        cell.badge.stringValue = quick + r.badge
        switch r.kind {
        case .calc: cell.icon.image = Icons.symbol("equal.circle.fill", size: 24); cell.icon.contentTintColor = .systemOrange
        case .web: cell.icon.image = Icons.symbol("globe", size: 22); cell.icon.contentTintColor = .systemBlue
        case .command:
            cell.icon.image = Icons.symbol(r.badge == "Content" || r.stayOpen ? "doc.text.magnifyingglass" : "command", size: 20)
            cell.icon.contentTintColor = .secondaryLabelColor
        case .setting:
            cell.icon.image = r.setting.map(SettingsIndex.icon) ?? SettingsIndex.appIcon
            cell.icon.contentTintColor = nil
        case .window, .process:
            let (img, tint) = modeIcon(r)
            cell.icon.image = img; cell.icon.contentTintColor = tint
        case .clip:
            cell.icon.contentTintColor = .secondaryLabelColor
            guard let e = r.clip else { break }
            switch e.kind {
            case .text: cell.icon.image = Icons.symbol(e.isURL ? "link" : "text.alignleft", size: 18)
            case .files:
                cell.icon.contentTintColor = nil
                let p = e.paths.first ?? ""
                cell.icon.image = Icons.icon(name: (p as NSString).lastPathComponent, path: p, isDir: isDirectory(p), isPackage: false)
            case .image:
                cell.icon.contentTintColor = nil
                cell.icon.image = Icons.symbol("photo", size: 18)
                if let u = ClipboardHistory.shared.imageURL(e) {
                    let id = e.id
                    DispatchQueue.global(qos: .userInitiated).async {
                        guard let img = Icons.downsampled(u, maxPixels: 64) else { return }
                        DispatchQueue.main.async { if row < self.results.count, self.results[row].clip?.id == id { cell.icon.image = img } }
                    }
                }
            }
        default:
            cell.icon.contentTintColor = nil
            if let p = r.path {
                if r.kind == .app || r.isPackage {
                    if let i = Icons.cachedExact(p) { cell.icon.image = i } else {
                        cell.icon.image = Icons.app
                        DispatchQueue.global(qos: .userInitiated).async {
                            let i = Icons.exact(p)
                            DispatchQueue.main.async { if row < self.results.count, self.results[row].path == p { cell.icon.image = i } }
                        }
                    }
                } else {
                    cell.icon.image = Icons.icon(name: r.title, path: p, isDir: r.kind == .folder, isPackage: false)
                }
            }
        }
        return cell
    }

    @objc private func doubleClicked() { activate(row: table.clickedRow, mods: []) }

    // MARK: actions menu (⌘K / right-click)

    private func actionsMenu(for row: Int) -> NSMenu? {
        guard row >= 0, row < results.count else { return nil }
        let r = results[row]
        let m = NSMenu()
        func add(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], symbol: String, _ f: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, key: key, mods: mods, action: f)
            i.image = Icons.symbol(symbol, size: 13)
            m.addItem(i)
        }
        if r.win != nil || r.proc != nil || r.app != nil { return modeMenu(for: row) }
        if let e = r.clip {
            add("Paste", "\r", [], symbol: "doc.on.clipboard") { [weak self] in self?.useClip(e, paste: true, plain: false) }
            if e.kind == .text {
                add("Paste as Plain Text", "\r", [.option], symbol: "textformat") { [weak self] in self?.useClip(e, paste: true, plain: true) }
            }
            add("Copy", "\r", [.command], symbol: "doc.on.doc") { [weak self] in self?.useClip(e, paste: false, plain: false) }
            if e.isURL, let u = URL(string: e.text.trimmingCharacters(in: .whitespaces)) {
                add("Open Link", "", [], symbol: "safari") { [weak self] in self?.hide(); NSWorkspace.shared.open(u) }
            }
            if e.kind == .files, let p = e.paths.first {
                add("Show in Explorer", "", [], symbol: "folder") { [weak self] in self?.hide(); AppDelegate.shared.reveal(p) }
            }
            if e.kind == .image, let u = ClipboardHistory.shared.imageURL(e) {
                add("Open in Preview", "", [], symbol: "photo") { [weak self] in self?.hide(); NSWorkspace.shared.open(u) }
            }
            m.addItem(.separator())
            add(e.pinned ? "Unpin" : "Pin to Top", "p", [.command, .shift], symbol: e.pinned ? "pin.slash" : "pin") { [weak self] in
                ClipboardHistory.shared.togglePin(e); self?.refreshClips(keep: row)
            }
            add("Delete", "\u{8}", [.command], symbol: "trash") { [weak self] in ClipboardHistory.shared.delete(e); self?.refreshClips(keep: row) }
            add("Clear History…", "", [], symbol: "xmark.bin") { [weak self] in self?.confirmClearClips() }
            return m
        }
        guard let path = r.path else {
            add("Run", "\r", [], symbol: "return") { [weak self] in self?.activate(row: row, mods: []) }
            return m
        }
        let url = URL(fileURLWithPath: path)
        add(r.kind == .app ? "Open App" : "Open", "\r", [], symbol: "arrow.up.forward.app") { [weak self] in self?.activate(row: row, mods: []) }
        if r.kind != .app {
            let sub = NSMenu()
            let def = NSWorkspace.shared.urlForApplication(toOpen: url)
            for app in NSWorkspace.shared.urlsForApplications(toOpen: url).prefix(20) {
                let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
                let i = ClosureMenuItem(title: name + (app == def ? " (default)" : ""), key: "", mods: []) { [weak self] in
                    self?.hide(); Usage.shared.record(path); FileOps.open([url], with: app)
                }
                let ic = Icons.exact(app.path).copy() as! NSImage; ic.size = NSSize(width: 16, height: 16); i.image = ic
                sub.addItem(i)
            }
            let ow = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            ow.image = Icons.symbol("square.grid.2x2", size: 13)
            ow.submenu = sub
            m.addItem(ow)
        }
        add("Show in Explorer", "\r", [.command], symbol: "folder") { [weak self] in self?.hide(); AppDelegate.shared.reveal(path) }
        add("Show in Finder", "\r", [.option], symbol: "faceid") { [weak self] in self?.hide(); NSWorkspace.shared.activateFileViewerSelecting([url]) }
        let dir = r.kind == .folder ? path : (path as NSString).deletingLastPathComponent
        add("Open in Terminal", "t", symbol: "terminal") { [weak self] in self?.hide(); FileOps.openInTerminal(dir) }
        for (n, u) in FileOps.editors.prefix(2) {
            if let line = r.line, let scheme = FileOps.editorURLScheme[n] {
                add("Open in \(n) at Line \(line)", symbol: "text.line.first.and.arrowtriangle.forward") { [weak self] in
                    self?.hide()
                    let enc = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
                    if let u = URL(string: "\(scheme)://file\(enc):\(line)") { NSWorkspace.shared.open(u) }
                }
            } else {
                add("Open in \(n)", symbol: "chevron.left.forwardslash.chevron.right") { [weak self] in self?.hide(); FileOps.open([url], with: u) }
            }
        }
        m.addItem(.separator())
        add("Copy Path", "c", symbol: "link") { [weak self] in FileOps.copyText(path); self?.flashFooter("Copied path") }
        add("Copy Name", "c", [.command, .option], symbol: "textformat") { [weak self] in FileOps.copyText((path as NSString).lastPathComponent); self?.flashFooter("Copied name") }
        add("Copy File", "c", [.command, .shift], symbol: "doc.on.doc") { [weak self] in FileOps.copy([url], cut: false); self?.flashFooter("Copied file — paste it anywhere") }
        if r.kind == .app, let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == path }) {
            m.addItem(.separator())
            add("Quit \(r.title)", "q", symbol: "xmark.circle") { [weak self] in running.terminate(); self?.flashFooter("Quit \(r.title)") }
            add("Force Quit \(r.title)", "q", [.command, .option], symbol: "bolt.slash") { [weak self] in running.forceTerminate(); self?.flashFooter("Force quit \(r.title)") }
        }
        m.addItem(.separator())
        if r.kind != .app || !path.hasPrefix("/System") {
            add("Move to Trash", "\u{8}", symbol: "trash") { [weak self] in self?.trash(row: row) }
        }
        add("Properties", "i", symbol: "info.circle") { [weak self] in
            self?.hide()
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &d)
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            let raw = RawEntry(name: (path as NSString).lastPathComponent, isDir: d.boolValue, isSymlink: false, isHidden: false, mtime: 0, size: size)
            NSApp.activate(ignoringOtherApps: true)
            InfoWindow.show([FileItem.make(raw, in: (path as NSString).deletingLastPathComponent)])
        }
        return m
    }

    private func confirmClearClips() {
        let a = NSAlert()
        a.messageText = "Clear clipboard history?"
        a.informativeText = "Removes everything except pinned items. This can't be undone."
        a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        menuOpen = true
        let ok = a.runModal() == .alertFirstButtonReturn
        menuOpen = false
        if ok { ClipboardHistory.shared.clearAll(); refreshClips(keep: 0) }
        if panel.isVisible { panel.makeKey(); panel.makeFirstResponder(field) }
    }

    private func showActionsMenu() {
        let row = table.selectedRow
        guard let m = actionsMenu(for: row) else { return }
        let rect = table.rect(ofRow: row)
        menuOpen = true
        m.popUp(positioning: nil, at: NSPoint(x: rect.maxX - 230, y: rect.maxY - 4), in: table)
        menuOpen = false
        if panel.isVisible { panel.makeKey(); panel.makeFirstResponder(field) }
    }

    private func trash(row: Int) {
        guard row < results.count, let p = results[row].path else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
            results.remove(at: row)
            table.reloadData()
            layoutPanel()
            if !results.isEmpty { table.selectRowIndexes([min(row, results.count - 1)], byExtendingSelection: false) }
            updatePreview()
            flashFooter("Moved “\((p as NSString).lastPathComponent)” to Trash")
        } catch { NSSound.beep(); flashFooter("Couldn't move to Trash: \(error.localizedDescription)") }
    }

    // MARK: keys

    private func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = mods.contains(.command)
        let sel = table.selectedRow
        if e.keyCode == 48 && mods.contains(.control) { cycleMode(mods.contains(.shift) ? -1 : 1); return true }   // ⌃⇥
        if handleModeKey(e, mods: mods, sel: sel) { return true }
        switch e.keyCode {
        case 53: // esc
            if !field.stringValue.isEmpty && mods.contains(.shift) { field.stringValue = ""; runQuery(""); return true }
            hide(); return true
        case 51 where mode == .clipboard && cmd:   // ⌘⌫ deletes the entry
            if sel >= 0, sel < results.count, let e = results[sel].clip { ClipboardHistory.shared.delete(e); refreshClips(keep: sel) }
            return true
        case 51 where mode != .search && field.stringValue.isEmpty:   // ⌫ on empty: back to search
            setMode(.search); runQuery(""); return true
        case 125: move(1); return true          // down
        case 126: move(-1); return true         // up
        case 36, 76: activate(row: sel, mods: mods); return true
        case 48: tabComplete(); return true
        default: break
        }
        if mods.contains(.control), let c = e.charactersIgnoringModifiers {
            if c == "n" || c == "j" { move(1); return true }
            if c == "p" || c == "k" { move(-1); return true }
        }
        if cmd, let c = e.charactersIgnoringModifiers?.lowercased() {
            if let n = Int(c), n >= 1, n <= 9, mode != .processes { activate(row: n - 1, mods: []); return true }
            switch c {
            case "k": showActionsMenu(); return true
            case "c" where mode == .clipboard && (field.currentEditor()?.selectedRange.length ?? 0) == 0:
                if sel >= 0, sel < results.count, let e = results[sel].clip { useClip(e, paste: false, plain: false) }
                return true
            case "c":
                let hasSel = (field.currentEditor()?.selectedRange.length ?? 0) > 0
                if !hasSel, sel >= 0, let p = results[sel].path {
                    if mods.contains(.shift) { FileOps.copy([URL(fileURLWithPath: p)], cut: false); flashFooter("Copied file — paste it anywhere"); return true }
                    let s = mods.contains(.option) ? (p as NSString).lastPathComponent : p
                    FileOps.copyText(s)
                    flashFooter(mods.contains(.option) ? "Copied name" : "Copied path: \(abbreviate(p))")
                    return true
                }
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil); return true
            case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil); return true
            case "x": NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil); return true
            case "a": field.currentEditor()?.selectAll(nil); return true
            case "z": field.currentEditor()?.undoManager?.undo(); return true
            case "o": activate(row: sel, mods: [.command]); return true
            case "i":
                if sel >= 0, let m = actionsMenu(for: sel), let item = m.items.last as? ClosureMenuItem { item.fire() }
                return true
            case "p" where mode == .clipboard && mods.contains(.shift):
                if sel >= 0, sel < results.count, let e = results[sel].clip { ClipboardHistory.shared.togglePin(e); refreshClips(keep: sel) }
                return true
            case "p":
                Config.shared.launcherPreview.toggle(); Config.shared.save()
                listTrailingConstraint?.constant = showPreview ? -previewW : 0
                let mid = topLeft.x + (showPreview ? 740 : 900) / 2
                topLeft.x = mid - width / 2
                layoutPanel(); updatePreview()
                return true
            case "t":
                if sel >= 0, let p = results[sel].path { hide(); FileOps.openInTerminal(isDirectory(p) ? p : (p as NSString).deletingLastPathComponent) }
                return true
            case "w", "q": hide(); return true
            case ",": hide(); AppDelegate.shared.openSettings(nil); return true
            default: break
            }
        }
        return false
    }

    private func setQuery(_ s: String) {
        field.stringValue = s
        field.currentEditor()?.selectedRange = NSRange(location: (s as NSString).length, length: 0)
        runQuery(s)
    }

    func flashFooter(_ s: String) {
        footer.stringValue = "✓ " + s
        footer.textColor = .systemGreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.footer.stringValue = self.currentHints; self.footer.textColor = .tertiaryLabelColor }
    }

    private func move(_ d: Int) {
        guard !results.isEmpty else { return }
        var n = max(0, min(results.count - 1, table.selectedRow + d))
        if results[n].kind == .header { n = firstSelectable(from: n, step: d > 0 ? 1 : -1) ?? firstSelectable(from: n, step: d > 0 ? -1 : 1) ?? table.selectedRow }
        guard n >= 0 else { return }
        table.selectRowIndexes([n], byExtendingSelection: false)
        // keep a section header visible above the first row of a section
        table.scrollRowToVisible(n > 0 && results[n - 1].kind == .header ? n - 1 : n)
    }

    private func isDirectory(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    private func tabComplete() {
        let sel = table.selectedRow
        guard sel >= 0, let p = results[sel].path else { return }
        var s = abbreviate(p)
        if results[sel].kind == .folder { s += "/" }
        field.stringValue = s
        field.currentEditor()?.selectedRange = NSRange(location: (s as NSString).length, length: 0)
        runQuery(s)
    }

    private func activate(row: Int, mods: NSEvent.ModifierFlags) {
        guard row >= 0, row < results.count else { return }
        let r = results[row]
        if let e = r.clip { useClip(e, paste: !mods.contains(.command), plain: mods.contains(.option)); return }
        if r.kind == .header { return }
        if activateModeRow(r, row: row, mods: mods) { return }
        if r.stayOpen { r.run?(); return }
        hide()
        if let run = r.run { run(); return }
        guard let p = r.path else { return }
        Usage.shared.record(p)
        if mods.contains(.command) { AppDelegate.shared.reveal(p); return }
        if mods.contains(.option) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]); return }
        let url = URL(fileURLWithPath: p)
        switch r.kind {
        case .app:
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .folder where Config.shared.openFoldersInExplorer:
            AppDelegate.shared.openFolder(p)
        default:
            NSWorkspace.shared.open(url)
        }
    }
}

/// NSMenuItem that runs a closure (keeps the actions menu compact).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, key: String, mods: NSEvent.ModifierFlags, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fireAction), keyEquivalent: key)
        keyEquivalentModifierMask = mods
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fireAction() { handler() }
    func fire() { handler() }
}
