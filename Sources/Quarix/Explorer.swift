import AppKit
import Quartz
import QuickLookThumbnailing
import Core

final class ExplorerWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
    NSCollectionViewDataSource, NSCollectionViewDelegate,
    NSTextFieldDelegate, NSSearchFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSMenuItemValidation {

    // UI
    private let table = FileTableView()
    private let grid = FileGridView()
    private let tableScroll = NSScrollView()
    private let gridScroll = NSScrollView()
    private let viewSeg = NSSegmentedControl()
    private var syncingGrid = false
    /// Icon view is on (per folder: remembered, or picked automatically for photo/video folders).
    private(set) var isGrid = false
    private let sidebar = SidebarView()
    private let pathField = NSTextField()
    private let searchField = NSSearchField()
    private let statusLeft = NSTextField(labelWithString: "")
    private let statusRight = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let cancelBtn = NSButton()
    private var job: TransferJob?
    private var jobTimer: Timer?
    private let crumbs = NSPathControl()
    private let preview = ExplorerPreview()
    private let previewBtn = NSButton()
    private let emptyLabel = NSTextField(labelWithString: "")
    private var previewWork: DispatchWorkItem?
    private var resortWork: DispatchWorkItem?
    private weak var splitView: NSSplitView?
    private let backBtn = NSButton(), fwdBtn = NSButton(), upBtn = NSButton(), refreshBtn = NSButton()
    private let undo = UndoManager()

    // State
    private(set) var currentPath: String
    private var allItems: [FileItem] = []
    private var items: [FileItem] = []
    private var history: [String] = [], future: [String] = []
    private var searchResults: [FileItem]?
    private var searchTitle = ""
    private var loadGen = 0
    private var watcher: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    private var pendingSelect: Set<String>?
    private var pendingRename: String?
    private var renaming: (row: Int, field: NSTextField, original: String)?
    private var sidebarRows: [SidebarRow] = []
    private var sortKey = "name", ascending = true
    private var readError = false
    private static let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()

    init(path: String) {
        currentPath = path
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.tabbingMode = .preferred
        win.tabbingIdentifier = "QuarixExplorer"
        win.minSize = NSSize(width: 560, height: 320)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        reloadSidebar()
        if !win.setFrameUsingName("ExplorerWindow") { win.center() }
        win.setFrameAutosaveName("ExplorerWindow")
        navigate(to: path, record: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - UI construction

    private func navButton(_ b: NSButton, _ symbol: String, _ tip: String, _ action: Selector) {
        b.image = Icons.symbol(symbol, size: 14, weight: .medium)
        b.bezelStyle = .accessoryBarAction
        b.isBordered = true
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        b.toolTip = tip
        b.target = self
        b.action = action
        b.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func buildUI() {
        guard let win = window else { return }
        let nav = makeNavBar()

        // Sidebar
        let sc = NSTableColumn(identifier: .init("s"))
        sidebar.addTableColumn(sc)
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowHeight = 26
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.target = self
        sidebar.action = #selector(sidebarClicked)
        sidebar.registerForDraggedTypes([.fileURL])
        sidebar.menuProvider = { [weak self] row in self?.sidebarMenu(row) }
        let sideScroll = NSScrollView()
        sideScroll.documentView = sidebar
        sideScroll.hasVerticalScroller = true
        sideScroll.drawsBackground = false

        // File table
        table.ctrl = self
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.usesAlternatingRowBackgroundColors = true
        table.style = .fullWidth
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle   // Name gives way so Date/Type/Size stay visible
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.allowsTypeSelect = true
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular
        for (id, title, w, minW) in [("name", "Name", 380.0, 120.0), ("match", "Match", 340.0, 100.0), ("folder", "Folder", 260.0, 80.0),
                                     ("date", "Date Modified", 170.0, 90.0), ("kind", "Type", 160.0, 60.0), ("size", "Size", 90.0, 50.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = w
            c.minWidth = minW
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            if id == "size" { c.headerCell.alignment = .right }
            c.maxWidth = ["date": 260, "kind": 280, "size": 140, "folder": 600, "match": 900][id] ?? 100_000
            c.isHidden = id == "folder" || id == "match"
            table.addTableColumn(c)
        }
        table.autosaveName = "ExplorerColumns"
        table.autosaveTableColumns = true
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: tableScroll.contentView, queue: .main) { [weak self] _ in
            self?.fitColumns()
        }

        // Icon view
        grid.ctrl = self
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.controlBackgroundColor]
        grid.registerForDraggedTypes([.fileURL])
        grid.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        grid.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        let flow = NSCollectionViewFlowLayout()
        flow.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        flow.minimumInteritemSpacing = 6
        flow.minimumLineSpacing = 10
        grid.collectionViewLayout = flow
        grid.register(FileGridItem.self, forItemWithIdentifier: FileGridItem.id)   // after setting the layout, which resets registrations
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.isHidden = true
        applyIconSize()

        let filesBox = NSView()
        for v in [tableScroll, gridScroll] { v.translatesAutoresizingMaskIntoConstraints = false; filesBox.addSubview(v)
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: filesBox.topAnchor), v.bottomAnchor.constraint(equalTo: filesBox.bottomAnchor),
                                         v.leadingAnchor.constraint(equalTo: filesBox.leadingAnchor), v.trailingAnchor.constraint(equalTo: filesBox.trailingAnchor)])
        }

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(sideScroll)
        split.addArrangedSubview(filesBox)
        split.addArrangedSubview(preview)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh - 1, forSubviewAt: 2)
        split.autosaveName = "ExplorerSplit3"
        sideScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true
        let pmin = preview.widthAnchor.constraint(greaterThanOrEqualToConstant: 240); pmin.priority = .defaultHigh; pmin.isActive = true
        filesBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        preview.isHidden = !Config.shared.explorerPreview
        splitView = split
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true
        filesBox.addSubview(emptyLabel)
        NSLayoutConstraint.activate([emptyLabel.centerXAnchor.constraint(equalTo: filesBox.centerXAnchor),
                                     emptyLabel.topAnchor.constraint(equalTo: filesBox.topAnchor, constant: 80)])

        // Status bar
        for l in [statusLeft, statusRight] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor; l.lineBreakMode = .byTruncatingMiddle }
        statusRight.alignment = .right
        progress.style = .bar
        progress.controlSize = .small
        progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progress.widthAnchor.constraint(equalToConstant: 180).isActive = true
        progress.isHidden = true
        cancelBtn.image = Icons.symbol("xmark.circle.fill", size: 12)
        cancelBtn.isBordered = false
        cancelBtn.toolTip = "Cancel"
        cancelBtn.target = self
        cancelBtn.action = #selector(cancelTransfer)
        cancelBtn.isHidden = true
        let status = NSStackView(views: [statusLeft, NSView(), progress, cancelBtn, statusRight])
        status.setCustomSpacing(4, after: progress)
        status.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 12)

        let content = NSView()
        let navSep = NSBox(); navSep.boxType = .separator
        for v in [nav, navSep, split, status] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            nav.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            nav.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            nav.heightAnchor.constraint(equalToConstant: 28),
            navSep.topAnchor.constraint(equalTo: nav.bottomAnchor, constant: 6),
            navSep.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navSep.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.topAnchor.constraint(equalTo: navSep.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 24),
        ])
        win.contentView = content
        DispatchQueue.main.async {
            if split.arrangedSubviews[0].frame.width < 175 || split.arrangedSubviews[0].frame.width > 400 {
                split.setPosition(200, ofDividerAt: 0)
            }
            if !self.preview.isHidden, self.preview.frame.width < 300 || self.preview.frame.width > split.bounds.width * 0.6 {
                split.setPosition(split.bounds.width - 340, ofDividerAt: 1)
            }
            self.fitColumns()
        }
        win.initialFirstResponder = table
    }

    private func makeNavBar() -> NSView {
        navButton(backBtn, "chevron.left", "Back (⌘[ or ⌥←)", #selector(goBack))
        navButton(fwdBtn, "chevron.right", "Forward (⌘] or ⌥→)", #selector(goForward))
        navButton(upBtn, "arrow.up", "Up to parent folder (⌘↑ or Backspace)", #selector(goUp))
        navButton(refreshBtn, "arrow.clockwise", "Refresh (⌘R / F5)", #selector(refresh))

        pathField.delegate = self
        pathField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        pathField.bezelStyle = .roundedBezel
        pathField.lineBreakMode = .byTruncatingHead
        pathField.cell?.isScrollable = true
        pathField.cell?.wraps = false
        pathField.placeholderString = "Type a path and press Return (⌘L)"
        pathField.toolTip = "Editable path — type or paste a location and press Return. ⌥⌘C copies it."
        pathField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        searchField.delegate = self
        searchField.placeholderString = "Filter  ·  ↩ search subfolders (ext:pdf …)"
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = true      // action fires on Return → recursive search
        searchField.target = self
        searchField.action = #selector(searchSubmitted)
        searchField.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let copyBtn = NSButton()
        navButton(copyBtn, "doc.on.doc", "Copy current folder path (⌥⌘C)", #selector(copyCurrentPath))

        crumbs.pathStyle = .standard
        crumbs.isEditable = false
        crumbs.focusRingType = .none
        crumbs.font = .systemFont(ofSize: 12.5)
        crumbs.target = self
        crumbs.action = #selector(crumbClicked)
        crumbs.toolTip = "Click a folder to jump there · click the current folder or empty space to type a path (⌘L)"
        let crumbMenu = NSMenu()
        for (t, sel) in [("Copy Path", #selector(copyCurrentPath)), ("Edit Path", #selector(focusPath))] as [(String, Selector)] {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: ""); i.target = self; crumbMenu.addItem(i)
        }
        crumbs.menu = crumbMenu
        let pathBox = NSView()
        pathBox.wantsLayer = true
        pathBox.layer?.cornerRadius = 6
        pathBox.layer?.borderWidth = 1
        pathBox.layer?.borderColor = NSColor.separatorColor.cgColor
        for v in [crumbs, pathField] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; pathBox.addSubview(v) }
        NSLayoutConstraint.activate([
            crumbs.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 4),
            crumbs.trailingAnchor.constraint(equalTo: pathBox.trailingAnchor, constant: -4),
            crumbs.centerYAnchor.constraint(equalTo: pathBox.centerYAnchor),
            pathField.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor),
            pathField.trailingAnchor.constraint(equalTo: pathBox.trailingAnchor),
            pathField.centerYAnchor.constraint(equalTo: pathBox.centerYAnchor),
            pathBox.heightAnchor.constraint(equalToConstant: 24),
        ])
        pathField.isHidden = true
        pathBox.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathBox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        crumbs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        navButton(previewBtn, "sidebar.right", "Show/hide the Preview pane (⇧⌘P)", #selector(togglePreviewPane))
        previewBtn.contentTintColor = Config.shared.explorerPreview ? .controlAccentColor : nil
        viewSeg.segmentCount = 2
        viewSeg.trackingMode = .selectOne
        viewSeg.segmentStyle = .separated
        viewSeg.setImage(Icons.symbol("list.bullet", size: 13, weight: .medium), forSegment: 0)
        viewSeg.setImage(Icons.symbol("square.grid.2x2", size: 13, weight: .medium), forSegment: 1)
        viewSeg.setToolTip("List (⌘1)", forSegment: 0)
        viewSeg.setToolTip("Icons with thumbnails (⌘2) · ⌘+ / ⌘− or pinch to resize", forSegment: 1)
        viewSeg.selectedSegment = 0
        viewSeg.target = self
        viewSeg.action = #selector(viewSegChanged)
        viewSeg.setContentHuggingPriority(.required, for: .horizontal)
        let bar = NSStackView(views: [backBtn, fwdBtn, upBtn, refreshBtn, pathBox, copyBtn, searchField, viewSeg, previewBtn])
        bar.spacing = 6
        bar.distribution = .fill
        bar.setCustomSpacing(10, after: refreshBtn)
        bar.setCustomSpacing(10, after: copyBtn)
        return bar
    }

    // MARK: - Navigation

    func navigate(to raw: String, record: Bool = true, select: String? = nil, intoPackage: Bool = false) {
        var path = Config.expand(raw)
        if path.isEmpty { return }
        if !path.hasPrefix("/") { path = (currentPath as NSString).appendingPathComponent(path) }
        path = (path as NSString).standardizingPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { NSSound.beep(); pathField.stringValue = currentPath; return }
        if !isDir.boolValue || (!intoPackage && path != "/" && NSWorkspace.shared.isFilePackage(atPath: path)) {
            // a file: go to its folder and select it
            navigate(to: (path as NSString).deletingLastPathComponent, record: record, select: (path as NSString).lastPathComponent)
            return
        }
        if record && path != currentPath { history.append(currentPath); future.removeAll() }
        currentPath = path
        searchResults = nil
        searchField.stringValue = ""
        pendingSelect = select.map { [$0] }
        updateChrome()
        load(scrollToTop: true)
        watch()
    }

    private func updateChrome() {
        let name = currentPath == "/" ? "Macintosh HD" : FileManager.default.displayName(atPath: currentPath)
        window?.title = searchResults != nil ? searchTitle : name
        window?.representedURL = URL(fileURLWithPath: currentPath)
        crumbs.url = URL(fileURLWithPath: currentPath, isDirectory: true)
        if window?.firstResponder != pathField.currentEditor() { pathField.stringValue = currentPath }
        backBtn.isEnabled = !history.isEmpty
        fwdBtn.isEnabled = !future.isEmpty
        upBtn.isEnabled = currentPath != "/"
        table.tableColumn(withIdentifier: .init("folder"))?.isHidden = searchResults == nil
        let showMatch = searchResults?.contains { !$0.snippet.isEmpty } ?? false
        table.tableColumn(withIdentifier: .init("match"))?.isHidden = !showMatch
        // saved column layouts predate this column, so keep it right after Name where it's visible
        let mi = table.column(withIdentifier: .init("match")), ni = table.column(withIdentifier: .init("name"))
        if showMatch, mi >= 0, ni >= 0, mi != ni + 1 { table.moveColumn(mi, toColumn: mi > ni ? ni + 1 : ni) }
        DispatchQueue.main.async { self.fitColumns() }
        // highlight sidebar
        if let i = sidebarRows.firstIndex(where: { if case .item(_, let p, _, _) = $0 { return p == currentPath }; return false }) {
            sidebar.selectRowIndexes([i], byExtendingSelection: false)
        } else { sidebar.deselectAll(nil) }
        AppDelegate.shared.explorerDidNavigate(self)
    }

    private func load(scrollToTop: Bool = false, keepSelection: Bool = false) {
        loadGen += 1
        let g = loadGen, dir = currentPath
        if keepSelection && pendingSelect == nil { pendingSelect = Set(selectedItems.map(\.name)) }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let raw = DirLister.list(dir)
            let items = (raw ?? []).map { FileItem.make($0, in: dir) }
            DispatchQueue.main.async {
                guard let self, g == self.loadGen else { return }
                self.readError = raw == nil
                self.allItems = items
                self.applyView(scrollToTop: scrollToTop)
            }
        }
    }

    /// Filter + sort + show. Preserves selection by name.
    private func applyView(scrollToTop: Bool = false) {
        let keep = pendingSelect ?? Set(selectedItems.map(\.path).map { ($0 as NSString).lastPathComponent })
        pendingSelect = nil
        let showHidden = Config.shared.showHiddenFiles
        var v = searchResults ?? allItems.filter { showHidden || !$0.isHidden }
        let f = Fold.foldBytes(searchResults == nil ? searchField.stringValue : "")
        if !f.isEmpty {
            v = v.filter { it in it.key.count >= f.count && it.key.withUnsafeBufferPointer { b in f.withUnsafeBufferPointer { q in memmem(b.baseAddress, b.count, q.baseAddress, q.count) != nil } } }
        }
        sort(&v)
        items = v
        if scrollToTop && searchResults == nil { chooseViewMode() }
        table.reloadData()
        if isGrid { syncingGrid = true; grid.reloadData(); syncingGrid = false }
        var sel = IndexSet()
        if !keep.isEmpty { for (i, it) in items.enumerated() where keep.contains(it.name) { sel.insert(i) } }
        selectIndexes(sel)
        if let first = sel.first { reveal(first) } else if scrollToTop { reveal(0) }
        if let r = pendingRename, let i = items.firstIndex(where: { $0.name == r }) {
            pendingRename = nil
            selectIndexes([i])
            reveal(i)
            DispatchQueue.main.async { self.beginRename(row: i) }
        }
        updateStatus()
        emptyLabel.isHidden = !items.isEmpty || readError
        emptyLabel.stringValue = searchResults != nil ? "No results"
            : (!searchField.stringValue.isEmpty ? "No items match “\(searchField.stringValue)”" : "This folder is empty")
        requestFolderSizes()
        schedulePreview()
    }

    // MARK: - List / icon view

    private var fileView: NSView { isGrid ? grid : table }

    /// Select rows in both views (the table holds the selection; the grid mirrors it).
    private func selectIndexes(_ s: IndexSet) {
        table.selectRowIndexes(s, byExtendingSelection: false)
        syncGridFromTable()
    }

    private func reveal(_ i: Int) {
        guard i >= 0, i < items.count else { return }
        if isGrid {
            grid.layoutSubtreeIfNeeded()
            grid.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: .nearestHorizontalEdge)
        } else { table.scrollRowToVisible(i) }
    }

    func gridSelectionChanged() {
        guard !syncingGrid else { return }
        syncingGrid = true
        table.selectRowIndexes(IndexSet(grid.selectionIndexPaths.map(\.item)), byExtendingSelection: false)
        syncingGrid = false
        refreshGridHighlights()
    }

    private func syncGridFromTable() {
        guard isGrid, !syncingGrid else { return }
        syncingGrid = true
        let want = Set(table.selectedRowIndexes.filter { $0 < items.count }.map { IndexPath(item: $0, section: 0) })
        if grid.selectionIndexPaths != want { grid.selectionIndexPaths = want }
        syncingGrid = false
        refreshGridHighlights()
    }

    /// Reload the icon view without losing the selection (reloadData clears it).
    private func reloadGrid() {
        let sel = table.selectedRowIndexes
        syncingGrid = true
        grid.reloadData()
        syncingGrid = false
        if table.selectedRowIndexes != sel { table.selectRowIndexes(sel, byExtendingSelection: false) }
        syncGridFromTable()
    }

    private func refreshGridHighlights() {
        for case let it as FileGridItem in grid.visibleItems() { it.refreshHighlight() }
    }

    private static let folderViewsKey = "ExplorerFolderViews"
    private static var folderViews: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: folderViewsKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: folderViewsKey) }
    }

    /// Remembered per folder; otherwise icons for folders that are mostly photos/videos (like Windows' Pictures template).
    private func chooseViewMode() {
        let want: Bool
        if let m = Self.folderViews[currentPath] { want = m == "grid" }
        else if Config.shared.explorerAutoIcons {
            let media = Set(QueryParser.kinds["image"]! + QueryParser.kinds["video"]!)
            let files = allItems.filter { !$0.isDir && !$0.isHidden }
            let n = files.reduce(0) { $0 + (media.contains(Icons.ext(of: $1.name)) ? 1 : 0) }
            want = n >= 6 && n * 10 >= files.count * 6
        } else { want = false }
        if want != isGrid { setGrid(want) }
    }

    private func setGrid(_ on: Bool) {
        let hadFocus = window?.firstResponder === table || window?.firstResponder === grid
        let sel = table.selectedRowIndexes
        isGrid = on
        gridScroll.isHidden = !on
        tableScroll.isHidden = on
        viewSeg.selectedSegment = on ? 1 : 0
        if on {
            reloadGrid()
        } else {
            for case let it as FileGridItem in grid.visibleItems() { if let r = it.request { QLThumbnailGenerator.shared.cancel(r); it.request = nil } }
        }
        if let f = sel.first { reveal(f) }
        if hadFocus { window?.makeFirstResponder(fileView) }
        window?.initialFirstResponder = fileView
    }

    /// User picked a view: remember it for this folder.
    private func userSetGrid(_ on: Bool) {
        if searchResults == nil {
            var d = Self.folderViews
            d[currentPath] = on ? "grid" : "list"
            if d.count > 2000 { d.removeAll() }
            Self.folderViews = d
        }
        if on != isGrid { setGrid(on) }
        window?.makeFirstResponder(fileView)
    }

    @objc private func viewSegChanged() { userSetGrid(viewSeg.selectedSegment == 1) }
    @objc func viewAsList(_ s: Any?) { userSetGrid(false) }
    @objc func viewAsIcons(_ s: Any?) { userSetGrid(true) }

    private static let iconSizes: [CGFloat] = [48, 64, 80, 96, 128, 160, 200, 256]
    @objc func biggerIcons(_ s: Any?) { zoomIcons(1) }
    @objc func smallerIcons(_ s: Any?) { zoomIcons(-1) }

    func zoomIcons(_ d: Int) {
        if !isGrid { userSetGrid(true); return }
        let cur = CGFloat(Config.shared.explorerIconSize)
        let i = Self.iconSizes.firstIndex { $0 >= cur } ?? 3
        let n = Self.iconSizes[max(0, min(Self.iconSizes.count - 1, i + d))]
        guard n != cur else { return }
        Config.shared.explorerIconSize = Int(n)
        Config.shared.save()
        for e in AppDelegate.shared.explorers { e.applyIconSize() }
    }

    func applyIconSize() {
        let s = CGFloat(Config.shared.explorerIconSize)
        guard let flow = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let w = max(s + 24, 92)
        flow.itemSize = NSSize(width: w, height: s + 14 + 34)
        if isGrid {
            reloadGrid()
            if let f = table.selectedRowIndexes.first { reveal(f) }
        }
    }

    func typeSelect(_ prefix: String) {
        let f = Fold.foldBytes(prefix)
        guard let i = items.firstIndex(where: { $0.key.starts(with: f) }) else { NSSound.beep(); return }
        selectIndexes([i]); reveal(i)
    }

    func gridDoubleClicked(_ i: Int, newTab: Bool) {
        guard i < items.count else { return }
        openSelection(newTab: newTab)
    }

    /// Keys shared by the list and the icon view. Returns true if handled.
    func handleFileKey(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection([.command, .option, .shift, .control])
        switch e.keyCode {
        case 36, 76: openSelection(newTab: m.contains(.command)); return true          // Return opens (like Windows)
        case 51:                                                                         // Backspace
            if m.contains(.command) { trashSelection(nil); return true }
            if m.isEmpty { goUp(nil); return true }
            return false
        case 117: m.contains(.shift) ? deletePermanently(nil) : trashSelection(nil); return true   // Fwd-Delete
        case 49 where m.isEmpty: toggleQuickLook(nil); return true                      // Space
        case 120: renameSelection(nil); return true                                      // F2
        case 96: refresh(nil); return true                                               // F5
        case 123 where m == .option: goBack(nil); return true                            // ⌥←
        case 124 where m == .option: goForward(nil); return true                         // ⌥→
        case 126 where m == .option || m == .command: goUp(nil); return true             // ⌥↑ / ⌘↑
        case 125 where m == .command: openSelection(newTab: false); return true          // ⌘↓
        case 53: selectIndexes([]); return true
        default: return false
        }
    }

    // MARK: - Folder sizes (background)

    private func requestFolderSizes() {
        guard Config.shared.explorerFolderSizes, searchResults == nil else { return }
        let dir = currentPath
        let folders = items.lazy.filter { $0.isFolder && !$0.isLink }.map(\.path).prefix(2000)
        FolderSizer.shared.request(Array(folders), stillNeeded: { [weak self] p in
            guard let self, self.window?.isVisible == true else { return false }
            return self.currentPath == dir && (p as NSString).deletingLastPathComponent == dir
        }) { [weak self] path, _ in self?.folderSizeArrived(path) }
    }

    private func folderSizeArrived(_ path: String) {
        guard let i = items.firstIndex(where: { $0.path == path }) else { return }
        let col = table.column(withIdentifier: .init("size"))
        if col >= 0 { table.reloadData(forRowIndexes: [i], columnIndexes: [col]) }
        if sortKey == "size" {
            resortWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.applyView() }
            resortWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
        }
        if table.selectedRowIndexes.contains(i) { updateStatus(); schedulePreview() }
    }

    private func effectiveSize(_ it: FileItem) -> Int64 {
        it.isFolder ? (FolderSizer.shared.cached(it.path) ?? -1) : it.size
    }

    // MARK: - Preview pane

    private func schedulePreview() {
        guard !preview.isHidden else { return }
        previewWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.preview.show(Array(self.selectedItems.prefix(500)), folderSize: { FolderSizer.shared.cached($0) })
        }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
    }

    @objc func togglePreviewPane(_ s: Any?) {
        Config.shared.explorerPreview.toggle()
        Config.shared.save()
        let on = Config.shared.explorerPreview
        for e in AppDelegate.shared.explorers { e.applyPreviewVisibility(on) }
    }

    /// Shrink/grow the Name column so every visible column fits without horizontal scrolling.
    private func fitColumns() {
        guard let clip = table.enclosingScrollView?.contentView, let name = table.tableColumn(withIdentifier: .init("name")) else { return }
        // widths saved by older versions could be huge (the last column used to stretch): clamp them back
        for c in table.tableColumns where c !== name && c.width > c.maxWidth { c.width = c.maxWidth }
        if let size = table.tableColumn(withIdentifier: .init("size")), size.width > 140 { size.width = 96 }
        let others = table.tableColumns.filter { !$0.isHidden && $0 !== name }.reduce(CGFloat(0)) { $0 + $1.width + table.intercellSpacing.width }
        let want = max(name.minWidth, clip.bounds.width - others - table.intercellSpacing.width - 6)
        if abs(name.width - want) > 1 { name.width = want }
    }

    func windowDidResize(_ notification: Notification) { fitColumns() }

    func applyPreviewVisibility(_ on: Bool) {
        preview.isHidden = !on
        previewBtn.contentTintColor = on ? .controlAccentColor : nil
        guard let split = splitView else { return }
        split.adjustSubviews()
        if on {
            split.layoutSubtreeIfNeeded()
            split.setPosition(split.bounds.width - 340, ofDividerAt: 1)
            schedulePreview()
        } else {
            preview.show([])
        }
        split.layoutSubtreeIfNeeded()
        fitColumns()
    }

    @objc func toggleFolderSizes(_ s: Any?) {
        Config.shared.explorerFolderSizes.toggle()
        Config.shared.save()
        for e in AppDelegate.shared.explorers { e.table.reloadData(); e.requestFolderSizes() }
    }

    private func sort(_ v: inout [FileItem]) {
        let asc = ascending, key = sortKey, foldersFirst = Config.shared.foldersFirst
        v.sort { a, b in
            if foldersFirst && a.isFolder != b.isFolder { return a.isFolder }
            var c: Int
            switch key {
            case "date": c = a.mtime == b.mtime ? 0 : (a.mtime < b.mtime ? -1 : 1)
            case "size":
                let sa = effectiveSize(a), sb = effectiveSize(b)
                c = sa == sb ? 0 : (sa < sb ? -1 : 1)
            case "kind": c = a.kind == b.kind ? 0 : (a.kind < b.kind ? -1 : 1)
            case "folder": c = a.folder == b.folder ? 0 : (a.folder < b.folder ? -1 : 1)
            default: c = 0
            }
            if c == 0 { c = FileItem.natCompare(a.key, b.key) }
            return asc ? c < 0 : c > 0
        }
    }

    private func updateStatus() {
        let sel = selectedItems
        var s = "\(items.count.formatted()) item\(items.count == 1 ? "" : "s")"
        if searchResults != nil { s = "\(items.count.formatted()) result\(items.count == 1 ? "" : "s")" }
        if !sel.isEmpty {
            let bytes = sel.reduce(Int64(0)) { $0 + max(0, $1.isFolder ? (FolderSizer.shared.cached($1.path) ?? 0) : $1.size) }
            s += "   ·   \(sel.count.formatted()) selected"
            if bytes > 0 { s += "  \(FileOps.formatSize(bytes))" }
        }
        let hidden = allItems.count - allItems.filter { !$0.isHidden }.count
        if !Config.shared.showHiddenFiles && hidden > 0 && searchResults == nil { s += "   ·   \(hidden) hidden (⇧⌘.)" }
        statusLeft.stringValue = readError && searchResults == nil
            ? "⚠︎ Can't read this folder — grant \(AppInfo.name) Full Disk Access (System Settings › Privacy & Security)" : s
        if let v = try? URL(fileURLWithPath: currentPath).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = v.volumeAvailableCapacityForImportantUsage {
            statusRight.stringValue = "\(FileOps.formatSize(free)) free"
        }
    }

    private func watch() {
        watcher?.cancel()
        let fd = open(currentPath, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s else { return }
            if s.data.contains(.delete) || s.data.contains(.rename), !FileManager.default.fileExists(atPath: self.currentPath) {
                self.navigate(to: (self.currentPath as NSString).deletingLastPathComponent, record: false); return
            }
            self.scheduleReload()
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        watcher = s
    }

    private func scheduleReload() {
        guard renaming == nil, searchResults == nil else { return }
        reloadWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.load(keepSelection: true) }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    // MARK: - Actions: navigation

    @objc func goBack(_ s: Any?) {
        guard let p = history.popLast() else { return }
        let from = currentPath
        future.append(from)
        navigate(to: p, record: false, select: nil)
        pendingSelect = nil
        selectChild(named: from)
    }
    @objc func goForward(_ s: Any?) {
        guard let p = future.popLast() else { return }
        history.append(currentPath)
        navigate(to: p, record: false)
    }
    @objc func goUp(_ s: Any?) {
        if searchResults != nil { clearSearch(); return }
        guard currentPath != "/" else { return }
        let from = currentPath
        navigate(to: (currentPath as NSString).deletingLastPathComponent, select: (from as NSString).lastPathComponent)
    }
    private func selectChild(named full: String) {
        if (full as NSString).deletingLastPathComponent == currentPath { pendingSelect = [(full as NSString).lastPathComponent] }
    }
    @objc func refresh(_ s: Any?) {
        if searchResults != nil { runRecursiveSearch(searchField.stringValue); return }
        FolderSizer.shared.invalidate(currentPath)
        load(keepSelection: true)
    }
    @objc func focusPath(_ s: Any?) { beginPathEdit() }

    private func beginPathEdit() {
        pathField.stringValue = currentPath
        crumbs.isHidden = true
        pathField.isHidden = false
        window?.makeFirstResponder(pathField)
        pathField.currentEditor()?.selectAll(nil)
    }

    private func endPathEdit() {
        pathField.isHidden = true
        crumbs.isHidden = false
    }

    @objc private func crumbClicked() {
        guard let item = crumbs.clickedPathItem, let u = item.url else { beginPathEdit(); return }
        let p = u.standardizedFileURL.path
        if p == currentPath { beginPathEdit(); return }
        let from = currentPath
        navigate(to: p)
        // select the folder we came from when jumping up
        if from.hasPrefix(p == "/" ? "/" : p + "/") {
            let child = String(from.dropFirst(p == "/" ? 1 : p.count + 1)).split(separator: "/").first.map(String.init)
            if let child { pendingSelect = [child] }
        }
    }
    @objc func focusSearch(_ s: Any?) { window?.makeFirstResponder(searchField) }
    @objc func goHome(_ s: Any?) { navigate(to: "~") }
    @objc func goDesktop(_ s: Any?) { navigate(to: "~/Desktop") }
    @objc func goDownloads(_ s: Any?) { navigate(to: "~/Downloads") }
    @objc func goDocuments(_ s: Any?) { navigate(to: "~/Documents") }
    @objc func goApplications(_ s: Any?) { navigate(to: "/Applications") }
    @objc func goRoot(_ s: Any?) { navigate(to: "/") }

    @objc func toggleHidden(_ s: Any?) {
        Config.shared.showHiddenFiles.toggle()
        Config.shared.save()
        AppDelegate.shared.explorers.forEach { $0.applyView() }
    }

    @objc func toggleFoldersFirst(_ s: Any?) {
        Config.shared.foldersFirst.toggle()
        Config.shared.save()
        AppDelegate.shared.explorers.forEach { $0.applyView() }
    }

    @objc override func newWindowForTab(_ sender: Any?) {
        let c = AppDelegate.shared.makeExplorer(path: currentPath)
        if let w = c.window { window?.addTabbedWindow(w, ordered: .above); w.makeKeyAndOrderFront(nil) }
    }
    @objc func newTab(_ s: Any?) { newWindowForTab(s) }

    func openInNewTab(_ path: String) {
        let c = AppDelegate.shared.makeExplorer(path: path)
        if let w = c.window { window?.addTabbedWindow(w, ordered: .above); w.makeKeyAndOrderFront(nil) }
    }

    // MARK: - Search

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as AnyObject?) === searchField {
            if searchField.stringValue.isEmpty && searchResults != nil { clearSearch(); return }
            if searchResults == nil { applyView() }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === pathField {
            if sel == #selector(NSResponder.insertNewline(_:)) {
                let p = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                window?.makeFirstResponder(fileView)
                navigate(to: p)
                return true
            }
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                pathField.stringValue = currentPath; window?.makeFirstResponder(fileView); endPathEdit(); return true
            }
            if sel == #selector(NSResponder.insertTab(_:)) { completePath(); return true }
        }
        if control === searchField {
            if sel == #selector(NSResponder.moveDown(_:)) {
                window?.makeFirstResponder(fileView)
                if table.selectedRow < 0 && !items.isEmpty { selectIndexes([0]) }
                return true
            }
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                searchField.stringValue = ""; clearSearch(); window?.makeFirstResponder(fileView); return true
            }
        }
        if let r = renaming, control === r.field, sel == #selector(NSResponder.cancelOperation(_:)) {
            r.field.stringValue = r.original
            window?.makeFirstResponder(fileView)
            return true
        }
        return false
    }

    /// Tab-completion in the path field.
    private func completePath() {
        let typed = Config.expand(pathField.stringValue)
        let dir = typed.hasSuffix("/") ? typed : (typed as NSString).deletingLastPathComponent
        let prefix = typed.hasSuffix("/") ? "" : (typed as NSString).lastPathComponent
        let fp = Fold.foldString(prefix)
        let matches = (DirLister.list(dir) ?? []).filter { $0.isDir && Fold.foldString($0.name).hasPrefix(fp) && (!$0.isHidden || prefix.hasPrefix(".")) }
            .map(\.name).sorted()
        guard !matches.isEmpty else { NSSound.beep(); return }
        var common = matches[0]
        for m in matches.dropFirst() { while !m.lowercased().hasPrefix(common.lowercased()) { common.removeLast() } }
        let base = dir == "/" ? "" : dir
        let completed = base + "/" + (matches.count == 1 ? matches[0] + "/" : (common.count >= prefix.count ? common : prefix))
        pathField.stringValue = completed
        pathField.currentEditor()?.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
    }

    @objc private func searchSubmitted() { runRecursiveSearch(searchField.stringValue) }

    /// Used by the URL scheme / automation: filter + search subfolders.
    func search(_ q: String) { searchField.stringValue = q; runRecursiveSearch(q) }

    private var searchGen = 0
    private func runRecursiveSearch(_ q: String) {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { clearSearch(); return }
        searchGen += 1
        let g = searchGen, scope = currentPath
        searchTitle = "Search “\(query)” in \(FileManager.default.displayName(atPath: scope))"
        statusLeft.stringValue = "Searching…"
        let index = AppDelegate.shared.index!
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let pq = QueryParser.parse(query)
            var f = pq.filter
            if f.scope == nil { f.scope = scope }
            if let phrase = pq.content {
                // search inside files under this folder
                var files = index.contentCandidates(filter: f, defaultExts: ContentSearch.textExts)
                if files.isEmpty { files = ExplorerWindowController.liveTextFiles(in: f.scope ?? scope, cancelled: { self?.searchGen != g }) }
                let hits = ContentSearch.search(phrase: phrase, textFiles: files, scope: f.scope ?? scope, limit: 500,
                                                accept: LauncherController.contentAcceptor(f), isCancelled: { self?.searchGen != g })
                let found = hits.map { h -> FileItem in
                    var it = FileItem.make(hit: SearchHit(path: h.path, name: (h.path as NSString).lastPathComponent, isDir: false, isPackage: false, mtime: h.mtime, score: 0))
                    it.snippet = h.snippet.map { "L\(h.line ?? 0): \($0)" } ?? "(matched by Spotlight)"
                    return it
                }
                DispatchQueue.main.async {
                    guard let self, g == self.searchGen else { return }
                    self.searchTitle = "Files containing “\(phrase)” in \(FileManager.default.displayName(atPath: scope))"
                    self.searchResults = found
                    self.updateChrome()
                    self.applyView(scrollToTop: true)
                    if !found.isEmpty && self.table.selectedRow < 0 { self.selectIndexes([0]) }
                    self.window?.makeFirstResponder(self.fileView)
                }
                return
            }
            var hits = index.search(text: pq.text, filter: f, limit: 3000)
            if hits.isEmpty && !pq.hasFilters { hits = ExplorerWindowController.liveSearch(query, in: scope, cancelled: { self?.searchGen != g }) }
            let found = hits.map(FileItem.make(hit:))
            DispatchQueue.main.async {
                guard let self, g == self.searchGen else { return }
                self.searchResults = found
                self.updateChrome()
                self.applyView(scrollToTop: true)
                if !found.isEmpty && self.table.selectedRow < 0 { self.selectIndexes([0]) }
                self.window?.makeFirstResponder(self.fileView)
            }
        }
    }

    /// Text/code files under a folder the index doesn't cover (other volumes, ~/Library…).
    private static func liveTextFiles(in root: String, cancelled: () -> Bool) -> [(path: String, mtime: Int)] {
        var out: [(String, Int)] = []
        var stack = [root]
        while let d = stack.popLast(), out.count < 50_000, !cancelled() {
            let base = d == "/" ? "" : d
            for e in DirLister.list(d) ?? [] where !e.isHidden {
                let p = base + "/" + e.name
                if e.isDir && !e.isSymlink { if !Config.shared.excludeNames.contains(e.name) && !e.name.hasSuffix(".app") { stack.append(p) } }
                else if ContentSearch.textExts.contains(Icons.ext(of: e.name)) && e.size < 8_000_000 { out.append((p, e.mtime)) }
            }
        }
        return out
    }

    /// Fallback for folders outside the index (other volumes, ~/Library…): parallel-free BFS, capped.
    private static func liveSearch(_ q: String, in root: String, cancelled: () -> Bool) -> [SearchHit] {
        let tokens = q.split(separator: " ").map { Fold.foldString(String($0)) }
        var out: [SearchHit] = []
        var queue = [root]
        var qi = 0
        let start = CFAbsoluteTimeGetCurrent()
        while qi < queue.count && out.count < 3000 && !cancelled() && CFAbsoluteTimeGetCurrent() - start < 8 {
            let d = queue[qi]; qi += 1
            let base = d == "/" ? "" : d
            for e in DirLister.list(d) ?? [] {
                let p = base + "/" + e.name
                let f = Fold.foldString(e.name)
                if tokens.allSatisfy({ f.contains($0) }) {
                    out.append(SearchHit(path: p, name: e.name, isDir: e.isDir, isPackage: false, mtime: e.mtime, score: 0))
                }
                if e.isDir && !e.isSymlink && !e.isHidden { queue.append(p) }
            }
        }
        return out
    }

    private func clearSearch() {
        searchGen += 1
        guard searchResults != nil else { applyView(); return }
        searchResults = nil
        updateChrome()
        applyView(scrollToTop: true)
    }

    // MARK: - Selection helpers

    var selectedItems: [FileItem] { table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0] : nil } }
    private var clickedIndex: Int { isGrid ? grid.clickedIndex : table.clickedRow }
    private var targetItems: [FileItem] {
        let r = clickedIndex
        if r >= 0 && !table.selectedRowIndexes.contains(r) && r < items.count { return [items[r]] }
        return selectedItems
    }
    private var currentURL: URL { URL(fileURLWithPath: currentPath, isDirectory: true) }

    func select(name: String) {
        if let i = items.firstIndex(where: { $0.name == name }) {
            selectIndexes([i]); reveal(i)
        } else { pendingSelect = [name] }
    }

    // MARK: - Opening

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        openSelection(newTab: NSEvent.modifierFlags.contains(.command))
    }

    func openSelection(newTab: Bool) {
        let sel = selectedItems
        guard !sel.isEmpty else { return }
        var files: [URL] = []
        var folders: [String] = []
        for it in sel {
            var target = it.path
            if it.isLink {
                target = (it.path as NSString).resolvingSymlinksInPath
                var d: ObjCBool = false
                if FileManager.default.fileExists(atPath: target, isDirectory: &d), d.boolValue, !NSWorkspace.shared.isFilePackage(atPath: target) {
                    folders.append(target); continue
                }
            }
            if it.isFolder { folders.append(target) } else { files.append(URL(fileURLWithPath: it.path)) }
        }
        if !files.isEmpty {
            for f in files { Usage.shared.record(f.path) }
            for f in files {
                if f.pathExtension == "app" { NSWorkspace.shared.openApplication(at: f, configuration: NSWorkspace.OpenConfiguration()) }
                else { NSWorkspace.shared.open(f) }
            }
        }
        if folders.count == 1 && files.isEmpty && !newTab { navigate(to: folders[0]) }
        else { folders.forEach(openInNewTab) }
    }

    @objc private func showPackageContents(_ s: Any?) {
        guard let it = targetItems.first, it.isPackage else { return }
        navigate(to: it.path, intoPackage: true)
    }

    @objc private func openWithApp(_ m: NSMenuItem) {
        guard let app = m.representedObject as? URL else { return }
        FileOps.open(targetItems.map(\.url), with: app)
    }

    @objc private func openWithOther(_ m: NSMenuItem) {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        let urls = targetItems.map(\.url)
        p.beginSheetModal(for: window!) { r in if r == .OK, let app = p.url { FileOps.open(urls, with: app) } }
    }

    @objc func openInTerminal(_ s: Any?) {
        let t = targetItems
        FileOps.openInTerminal(t.count == 1 && t[0].isFolder ? t[0].path : currentPath)
    }

    @objc private func openInEditor(_ m: NSMenuItem) {
        guard let app = m.representedObject as? URL else { return }
        let t = targetItems
        FileOps.open(t.isEmpty ? [currentURL] : t.map(\.url), with: app)
    }

    @objc func revealInFinder(_ s: Any?) {
        let t = targetItems
        if t.isEmpty { NSWorkspace.shared.open(currentURL) } else { NSWorkspace.shared.activateFileViewerSelecting(t.map(\.url)) }
    }

    @objc private func openInNewTabAction(_ s: Any?) { targetItems.filter(\.isFolder).forEach { openInNewTab($0.path) } }

    @objc private func openInNewWindowAction(_ s: Any?) {
        for f in targetItems.filter(\.isFolder) { AppDelegate.shared.makeExplorer(path: f.path).showWindow(nil) }
    }

    @objc private func openContainingFolder(_ s: Any?) {
        guard let it = targetItems.first else { return }
        let parent = (it.path as NSString).deletingLastPathComponent
        searchResults = nil
        navigate(to: parent, select: it.name)
    }

    // MARK: - Clipboard

    @objc func copy(_ s: Any?) {
        let t = targetItems
        if t.isEmpty { return }
        FileOps.copy(t.map(\.url), cut: false)
        flash("Copied \(t.count) item\(t.count == 1 ? "" : "s")")
    }
    @objc func cut(_ s: Any?) {
        let t = targetItems
        if t.isEmpty { return }
        FileOps.copy(t.map(\.url), cut: true)
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<items.count), columnIndexes: [max(0, table.column(withIdentifier: .init("name")))])
        if isGrid { for case let it as FileGridItem in grid.visibleItems() { it.dimmed = FileOps.cutPaths.contains(it.path) } }
        flash("Cut \(t.count) item\(t.count == 1 ? "" : "s") — paste to move")
    }
    @objc func paste(_ s: Any?) { pasteInto(pasteTarget, forceMove: false) }
    @objc func pasteMove(_ s: Any?) { pasteInto(pasteTarget, forceMove: true) }

    private var pasteTarget: URL {
        let t = targetItems
        if clickedIndex >= 0, t.count == 1, t[0].isFolder { return t[0].url }
        return currentURL
    }

    private func pasteInto(_ dir: URL, forceMove: Bool) {
        let urls = FileOps.clipboardURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        let move = forceMove || FileOps.clipboardIsCut
        transfer(urls, into: dir, move: move)
        if move { FileOps.clearCut() }
    }

    func transfer(_ urls: [URL], into dir: URL, move: Bool) {
        guard job == nil else { NSSound.beep(); flash("Another transfer is running in this window"); return }
        let clashes = TransferJob.conflicts(urls, dest: dir)
        guard !clashes.isEmpty, let w = window else { startTransfer(urls, into: dir, move: move, conflict: .keepBoth); return }
        let a = NSAlert()
        let folder = FileManager.default.displayName(atPath: dir.path)
        a.messageText = clashes.count == 1 ? "“\(clashes[0].lastPathComponent)” already exists in “\(folder)”"
                                           : "\(clashes.count) items with the same names already exist in “\(folder)”"
        let list = clashes.prefix(6).map { "• " + $0.lastPathComponent }.joined(separator: "\n") + (clashes.count > 6 ? "\n…and \(clashes.count - 6) more" : "")
        a.informativeText = (clashes.count > 1 ? list + "\n\n" : "") + "Replaced items go to the Trash, so ⌘Z can bring them back."
        a.addButton(withTitle: "Replace")
        a.addButton(withTitle: "Keep Both")
        a.addButton(withTitle: "Skip")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: w) { [weak self] r in
            switch r {
            case .alertFirstButtonReturn: self?.startTransfer(urls, into: dir, move: move, conflict: .replace)
            case .alertSecondButtonReturn: self?.startTransfer(urls, into: dir, move: move, conflict: .keepBoth)
            case .alertThirdButtonReturn: self?.startTransfer(urls, into: dir, move: move, conflict: .skip)
            default: break
            }
        }
    }

    private func startTransfer(_ urls: [URL], into dir: URL, move: Bool, conflict: TransferJob.Conflict) {
        let j = TransferJob(sources: urls, dest: dir, move: move, conflict: conflict)
        job = j
        progress.doubleValue = 0
        // show progress only if it takes a moment (instant clones/renames stay quiet)
        jobTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self, let j = self.job else { t.invalidate(); return }
            let snap = j.snapshot()
            self.progress.isHidden = false
            self.cancelBtn.isHidden = false
            self.progress.doubleValue = snap.fraction
            self.statusLeft.stringValue = snap.text
        }
        j.run { [weak self] done, replaced, errors, cancelled in
            guard let self else { return }
            self.jobTimer?.invalidate(); self.jobTimer = nil
            FolderSizer.shared.invalidate(dir.path)
            for u in urls where move { FolderSizer.shared.invalidate(u.deletingLastPathComponent().path) }
            self.job = nil
            self.progress.isHidden = true
            self.cancelBtn.isHidden = true
            if dir.standardizedFileURL.path == self.currentPath { self.pendingSelect = Set(done.map { $0.to.lastPathComponent }) }
            self.registerUndoTransfer(done, move: move, replaced: replaced)
            if !errors.isEmpty { self.alert("Some items could not be \(move ? "moved" : "copied")", errors.joined(separator: "\n")) }
            self.load(keepSelection: false)
            if cancelled { self.flash("Cancelled — \(done.count) of \(urls.count) item\(urls.count == 1 ? "" : "s") finished") }
            else if !done.isEmpty { self.flash("\(move ? "Moved" : "Copied") \(done.count) item\(done.count == 1 ? "" : "s")  (⌘Z to undo)") }
        }
    }

    @objc private func cancelTransfer() { job?.cancel(); statusLeft.stringValue = "Cancelling…" }

    private func registerUndoTransfer(_ done: [FileOps.Transfer], move: Bool, replaced: [(URL, URL)] = []) {
        guard !done.isEmpty else { return }
        undo.registerUndo(withTarget: self) { me in
            if move {
                for t in done { try? FileManager.default.moveItem(at: t.to, to: t.from) }
            } else {
                for t in done { try? FileManager.default.trashItem(at: t.to, resultingItemURL: nil) }
            }
            for (orig, trashed) in replaced { try? FileManager.default.moveItem(at: trashed, to: orig) }
            me.load(keepSelection: true)
        }
        undo.setActionName(move ? "Move" : "Copy")
    }

    @objc func copyPath(_ s: Any?) {
        let t = targetItems
        FileOps.copyText(t.isEmpty ? currentPath : t.map(\.path).joined(separator: "\n"))
        flash(t.isEmpty ? "Copied folder path" : "Copied path\(t.count == 1 ? "" : "s")")
    }
    @objc func copyCurrentPath(_ s: Any?) { FileOps.copyText(currentPath); flash("Copied “\(currentPath)”") }
    @objc private func copyName(_ s: Any?) { FileOps.copyText(targetItems.map(\.name).joined(separator: "\n")); flash("Copied name") }
    @objc private func copyQuotedPath(_ s: Any?) {
        FileOps.copyText(targetItems.map { FileOps.shellQuote($0.path) }.joined(separator: " ")); flash("Copied shell-quoted path")
    }
    @objc private func copyParentPath(_ s: Any?) {
        guard let t = targetItems.first else { return }
        FileOps.copyText((t.path as NSString).deletingLastPathComponent); flash("Copied parent folder path")
    }
    @objc private func copyFileURL(_ s: Any?) { FileOps.copyText(targetItems.map { $0.url.absoluteString }.joined(separator: "\n")); flash("Copied file:// URL") }
    @objc private func copyTildePath(_ s: Any?) {
        let h = NSHomeDirectory()
        FileOps.copyText(targetItems.map { $0.path.hasPrefix(h) ? "~" + $0.path.dropFirst(h.count) : $0.path }.joined(separator: "\n"))
        flash("Copied ~ path")
    }

    // MARK: - Create / rename / delete

    @objc func newFolder(_ s: Any?) { create(dir: true) }
    @objc func newTextFile(_ s: Any?) { create(dir: false) }

    private func create(dir: Bool) {
        if searchResults != nil { clearSearch() }
        let u = dir ? FileOps.uniqueNew("New Folder", ext: "", in: currentURL) : FileOps.uniqueNew("New Text Document", ext: "txt", in: currentURL)
        do {
            if dir { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false) }
            else { try Data().write(to: u, options: .withoutOverwriting) }
        } catch { alert("Couldn't create item", error.localizedDescription); return }
        undo.registerUndo(withTarget: self) { me in try? FileManager.default.trashItem(at: u, resultingItemURL: nil); me.load() }
        undo.setActionName(dir ? "New Folder" : "New File")
        pendingRename = u.lastPathComponent
        load()
    }

    @objc func renameSelection(_ s: Any?) {
        let sel = targetItems
        if sel.count > 1 { batchRename(sel); return }
        let r = clickedIndex >= 0 ? clickedIndex : table.selectedRow
        if r >= 0 { beginRename(row: r) }
    }

    private func beginRename(row: Int) {
        guard row < items.count else { return }
        selectIndexes([row])
        reveal(row)
        let field: NSTextField?
        if isGrid {
            grid.layoutSubtreeIfNeeded()
            let gi = grid.item(at: IndexPath(item: row, section: 0)) as? FileGridItem
            gi?.label.isSelectable = true
            gi?.label.maximumNumberOfLines = 4
            field = gi?.label
        } else {
            let col = table.column(withIdentifier: .init("name"))
            guard col >= 0 else { return }
            field = (table.view(atColumn: col, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
        }
        guard let tf = field else { return }
        tf.isEditable = true
        tf.delegate = self
        renaming = (row, tf, items[row].name)
        window?.makeFirstResponder(tf)
        if let ed = tf.currentEditor() {
            let name = items[row].name as NSString
            let ext = name.pathExtension
            let stemLen = !items[row].isFolder || items[row].isPackage ? (ext.isEmpty ? name.length : name.length - ext.count - 1) : name.length
            ed.selectedRange = NSRange(location: 0, length: max(0, stemLen))   // Windows-style: select name without extension
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as AnyObject?) === pathField { endPathEdit(); return }
        guard let r = renaming, (obj.object as AnyObject?) === r.field else { return }
        renaming = nil
        r.field.isEditable = false
        if isGrid { r.field.maximumNumberOfLines = 2 }
        let newName = r.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.row < items.count else { return }
        let item = items[r.row]
        defer { window?.makeFirstResponder(fileView) }
        guard !newName.isEmpty, newName != item.name else { r.field.stringValue = item.name; return }
        if newName.contains("/") { r.field.stringValue = item.name; alert("Invalid name", "Names can't contain “/”."); return }
        let from = item.url
        let to = from.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: from, to: to)
            undo.registerUndo(withTarget: self) { me in try? FileManager.default.moveItem(at: to, to: from); me.load(keepSelection: true) }
            undo.setActionName("Rename")
            if searchResults != nil, let i = searchResults?.firstIndex(where: { $0.path == item.path }) {
                let old = searchResults![i]
                searchResults![i] = FileItem(name: newName, path: to.path, isDir: old.isDir, isPackage: old.isPackage, isHidden: newName.hasPrefix("."),
                                             isLink: old.isLink, size: old.size, mtime: old.mtime, kind: Icons.kind(name: newName, isDir: old.isDir, isPackage: old.isPackage),
                                             key: Fold.foldBytes(newName), folder: old.folder)
            }
            pendingSelect = [newName]
            if searchResults != nil { applyView() } else { load() }
        } catch {
            r.field.stringValue = item.name
            alert("Couldn't rename “\(item.name)”", error.localizedDescription)
        }
    }

    @objc func trashSelection(_ s: Any?) {
        let t = targetItems
        guard !t.isEmpty else { return }
        var moved: [(URL, URL)] = []
        var errors: [String] = []
        let nextRow = (table.selectedRowIndexes.last ?? 0) + 1 - t.count
        for it in t {
            var res: NSURL?
            do { try FileManager.default.trashItem(at: it.url, resultingItemURL: &res); if let r = res as URL? { moved.append((it.url, r)) } }
            catch { errors.append("\(it.name): \(error.localizedDescription)") }
        }
        if !moved.isEmpty {
            undo.registerUndo(withTarget: self) { me in
                for (orig, trashed) in moved { try? FileManager.default.moveItem(at: trashed, to: orig) }
                me.pendingSelect = Set(moved.map { $0.0.lastPathComponent })
                me.load()
            }
            undo.setActionName("Move to Trash")
        }
        if !errors.isEmpty { alert("Couldn't move to Trash", errors.joined(separator: "\n")) }
        if searchResults != nil { searchResults?.removeAll { r in moved.contains { $0.0.path == r.path } }; applyView() }
        else {
            let remaining = items.enumerated().filter { e in !moved.contains { $0.0.path == e.element.path } }
            let keepIdx = min(max(0, nextRow), max(0, remaining.count - 1))
            if keepIdx < remaining.count { pendingSelect = [remaining[keepIdx].element.name] }
            load()
        }
        flash("Moved \(moved.count) item\(moved.count == 1 ? "" : "s") to Trash  (⌘Z to undo)")
    }

    @objc func deletePermanently(_ s: Any?) {
        let t = targetItems
        guard !t.isEmpty else { return }
        let a = NSAlert()
        a.messageText = t.count == 1 ? "Permanently delete “\(t[0].name)”?" : "Permanently delete \(t.count) items?"
        a.informativeText = "This can't be undone. The items will NOT go to the Trash."
        a.alertStyle = .critical
        a.addButton(withTitle: "Delete Permanently")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window!) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            var errors: [String] = []
            for it in t { do { try FileManager.default.removeItem(at: it.url) } catch { errors.append("\(it.name): \(error.localizedDescription)") } }
            if !errors.isEmpty { self?.alert("Some items couldn't be deleted", errors.joined(separator: "\n")) }
            if self?.searchResults != nil { self?.searchResults?.removeAll { r in t.contains { $0.path == r.path } }; self?.applyView() }
            else { self?.load() }
        }
    }

    @objc func duplicate(_ s: Any?) {
        let t = targetItems
        guard !t.isEmpty else { return }
        let dir = URL(fileURLWithPath: (t[0].path as NSString).deletingLastPathComponent, isDirectory: true)
        transfer(t.map(\.url), into: dir, move: false)
    }

    @objc func compress(_ s: Any?) {
        let t = targetItems
        guard !t.isEmpty else { return }
        statusLeft.stringValue = "Compressing…"
        FileOps.compress(t.map(\.url), in: URL(fileURLWithPath: (t[0].path as NSString).deletingLastPathComponent)) { [weak self] u, err in
            if let err { self?.alert("Compression failed", err) }
            if let u { self?.pendingSelect = [u.lastPathComponent] }
            self?.load()
        }
    }

    @objc private func extract(_ s: Any?) {
        for t in targetItems where t.name.lowercased().hasSuffix(".zip") {
            FileOps.extract(t.url) { [weak self] err in if let err { self?.alert("Extraction failed", err) }; self?.load(keepSelection: true) }
        }
    }

    @objc func getInfo(_ s: Any?) {
        let t = targetItems
        if t.isEmpty, let it = DirLister.list((currentPath as NSString).deletingLastPathComponent)?.first(where: { $0.name == (currentPath as NSString).lastPathComponent }) {
            InfoWindow.show([FileItem.make(it, in: (currentPath as NSString).deletingLastPathComponent)])
        } else { InfoWindow.show(t) }
    }

    @objc private func pinFolder(_ s: Any?) {
        let paths = targetItems.filter(\.isFolder).map(\.path)
        for p in paths.isEmpty ? [currentPath] : paths where !Config.shared.pinnedFolders.contains(p) { Config.shared.pinnedFolders.append(p) }
        Config.shared.save()
        AppDelegate.shared.explorers.forEach { $0.reloadSidebar() }
    }

    @objc private func unpinFolder(_ m: NSMenuItem) {
        guard let p = m.representedObject as? String else { return }
        Config.shared.pinnedFolders.removeAll { $0 == p }
        Config.shared.save()
        AppDelegate.shared.explorers.forEach { $0.reloadSidebar() }
    }

    @objc private func sortBy(_ m: NSMenuItem) {
        guard let k = m.representedObject as? String else { return }
        table.sortDescriptors = [NSSortDescriptor(key: k, ascending: k == sortKey ? !ascending : (k == "name" || k == "kind" || k == "folder"))]
    }

    // MARK: - Quick Look

    @objc func toggleQuickLook(_ s: Any?) {
        guard let p = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && p.isVisible { p.orderOut(nil) } else { p.makeKeyAndOrderFront(nil) }
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedItems.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { selectedItems[index].url as NSURL }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        let arrows: Set<UInt16> = isGrid ? [123, 124, 125, 126] : [125, 126]
        if event.type == .keyDown && arrows.contains(event.keyCode) {
            if isGrid { grid.keyDown(with: event) } else { table.keyDown(with: event) }
            panel.reloadData(); return true
        }
        return false
    }
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let r = table.selectedRowIndexes.first, let w = window else { return .zero }
        if isGrid {
            guard let gi = grid.item(at: IndexPath(item: r, section: 0)) as? FileGridItem else { return .zero }
            return w.convertToScreen(gi.icon.convert(gi.icon.bounds, to: nil))
        }
        let rect = table.convert(table.rect(ofRow: r), to: nil)
        return w.convertToScreen(rect)
    }

    // MARK: - Menus

    private func item(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], symbol: String? = nil) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        m.keyEquivalentModifierMask = mods
        m.target = self
        if let symbol { m.image = Icons.symbol(symbol, size: 13) }
        return m
    }

    func contextMenu(forRow row: Int) -> NSMenu {
        let menu = NSMenu()
        let t = targetItems
        if t.isEmpty { return backgroundMenu() }
        let one = t.count == 1 ? t[0] : nil
        menu.addItem(item("Open", #selector(openSelectionAction), "\r", [], symbol: "arrow.up.forward.app"))
        if t.contains(where: \.isFolder) {
            menu.addItem(item("Open in New Tab", #selector(openInNewTabAction), symbol: "plus.square.on.square"))
            menu.addItem(item("Open in New Window", #selector(openInNewWindowAction), symbol: "macwindow.badge.plus"))
        }
        if let one, !one.isFolder || one.isPackage {
            let sub = NSMenu()
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: one.url)
            let def = NSWorkspace.shared.urlForApplication(toOpen: one.url)
            for a in apps.prefix(25) {
                let mi = NSMenuItem(title: FileManager.default.displayName(atPath: a.path).replacingOccurrences(of: ".app", with: "") + (a == def ? " (default)" : ""),
                                    action: #selector(openWithApp), keyEquivalent: "")
                mi.target = self; mi.representedObject = a
                let ic = Icons.exact(a.path).copy() as! NSImage; ic.size = NSSize(width: 16, height: 16); mi.image = ic
                sub.addItem(mi)
                if a == def && apps.count > 1 { sub.addItem(.separator()) }
            }
            sub.addItem(.separator())
            sub.addItem(item("Other…", #selector(openWithOther)))
            let ow = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            ow.image = Icons.symbol("square.grid.2x2", size: 13)
            ow.submenu = sub
            menu.addItem(ow)
        }
        if one?.isPackage == true { menu.addItem(item("Show Package Contents", #selector(showPackageContents), symbol: "shippingbox")) }
        if searchResults != nil { menu.addItem(item("Open Containing Folder", #selector(openContainingFolder), symbol: "folder")) }
        menu.addItem(.separator())
        // Copy path submenu, the most-requested Windows feature
        menu.addItem(item("Copy Path", #selector(copyPath), "c", [.command, .option], symbol: "link"))
        let cp = NSMenu()
        cp.addItem(item("Copy Name", #selector(copyName)))
        cp.addItem(item("Copy Path with ~", #selector(copyTildePath)))
        cp.addItem(item("Copy Shell-Quoted Path", #selector(copyQuotedPath)))
        cp.addItem(item("Copy Parent Folder Path", #selector(copyParentPath)))
        cp.addItem(item("Copy as file:// URL", #selector(copyFileURL)))
        let cpi = NSMenuItem(title: "Copy As", action: nil, keyEquivalent: "")
        cpi.image = Icons.symbol("doc.on.clipboard", size: 13)
        cpi.submenu = cp
        menu.addItem(cpi)
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(cut(_:)), "x", symbol: "scissors"))
        menu.addItem(item("Copy", #selector(copy(_:)), "c", symbol: "doc.on.doc"))
        if !FileOps.clipboardURLs.isEmpty, one?.isFolder == true {
            menu.addItem(item("Paste into Folder", #selector(paste(_:)), "v", symbol: "doc.on.clipboard"))
        }
        menu.addItem(item("Duplicate", #selector(duplicate), "d", symbol: "plus.square.on.square"))
        menu.addItem(item(t.count > 1 ? "Rename \(t.count) Items…" : "Rename", #selector(renameSelection), String(Character(UnicodeScalar(NSF2FunctionKey)!)), [], symbol: "pencil"))
        menu.addItem(item("Move to Trash", #selector(trashSelection), "\u{8}", [.command], symbol: "trash"))
        menu.addItem(item("Delete Permanently…", #selector(deletePermanently), "\u{8}", [.command, .option], symbol: "xmark.bin"))
        menu.addItem(.separator())
        menu.addItem(item("Compress to ZIP", #selector(compress), symbol: "doc.zipper"))
        if t.contains(where: { $0.name.lowercased().hasSuffix(".zip") }) { menu.addItem(item("Extract Here", #selector(extract), symbol: "arrow.up.bin")) }
        menu.addItem(item("Quick Look", #selector(toggleQuickLook), " ", [], symbol: "eye"))
        menu.addItem(.separator())
        menu.addItem(item("Open in Terminal", #selector(openInTerminal), symbol: "terminal"))
        for (n, u) in FileOps.editors.prefix(3) {
            let m = item("Open in \(n)", #selector(openInEditor(_:)), symbol: "chevron.left.forwardslash.chevron.right")
            m.representedObject = u
            menu.addItem(m)
        }
        menu.addItem(item("Show in Finder", #selector(revealInFinder), "r", [.command, .shift], symbol: "faceid"))
        if t.contains(where: \.isFolder) { menu.addItem(item("Pin to Sidebar", #selector(pinFolder), symbol: "pin")) }
        menu.addItem(.separator())
        menu.addItem(item("Properties", #selector(getInfo), "i", symbol: "info.circle"))
        return menu
    }

    private func backgroundMenu() -> NSMenu {
        let menu = NSMenu()
        let newMenu = NSMenu()
        newMenu.addItem(item("Folder", #selector(newFolder), "n", [.command, .shift], symbol: "folder.badge.plus"))
        newMenu.addItem(item("Text Document", #selector(newTextFile), "n", [.command, .option], symbol: "doc.badge.plus"))
        let nm = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
        nm.image = Icons.symbol("plus", size: 13)
        nm.submenu = newMenu
        menu.addItem(nm)
        menu.addItem(.separator())
        let paste = item("Paste", #selector(paste(_:)), "v", symbol: "doc.on.clipboard")
        paste.isEnabled = !FileOps.clipboardURLs.isEmpty
        menu.addItem(paste)
        menu.addItem(.separator())
        menu.addItem(item("Copy Folder Path", #selector(copyCurrentPath), "c", [.command, .option], symbol: "link"))
        menu.addItem(item("Open in Terminal", #selector(openInTerminal), symbol: "terminal"))
        for (n, u) in FileOps.editors.prefix(3) {
            let m = item("Open in \(n)", #selector(openInEditor(_:)), symbol: "chevron.left.forwardslash.chevron.right")
            m.representedObject = u
            menu.addItem(m)
        }
        menu.addItem(item("Show in Finder", #selector(revealInFinder), symbol: "faceid"))
        menu.addItem(item("Pin This Folder to Sidebar", #selector(pinFolder), symbol: "pin"))
        menu.addItem(.separator())
        let sortMenu = NSMenu()
        for (t, k) in [("Name", "name"), ("Date Modified", "date"), ("Type", "kind"), ("Size", "size")] {
            let m = item(t, #selector(sortBy(_:)))
            m.representedObject = k
            m.state = sortKey == k ? .on : .off
            sortMenu.addItem(m)
        }
        sortMenu.addItem(.separator())
        let ff = item("Folders First", #selector(toggleFoldersFirst))
        ff.state = Config.shared.foldersFirst ? .on : .off
        sortMenu.addItem(ff)
        let sm = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sm.image = Icons.symbol("arrow.up.arrow.down", size: 13)
        sm.submenu = sortMenu
        menu.addItem(sm)
        let vl = item("View as List", #selector(viewAsList), "1", symbol: "list.bullet"); vl.state = isGrid ? .off : .on
        let vi = item("View as Icons", #selector(viewAsIcons), "2", symbol: "square.grid.2x2"); vi.state = isGrid ? .on : .off
        menu.addItem(vl); menu.addItem(vi)
        let h = item("Show Hidden Files", #selector(toggleHidden), ".", [.command, .shift], symbol: "eye.slash")
        h.state = Config.shared.showHiddenFiles ? .on : .off
        menu.addItem(h)
        menu.addItem(item("Refresh", #selector(refresh), "r", symbol: "arrow.clockwise"))
        menu.addItem(.separator())
        menu.addItem(item("Properties", #selector(getInfo), "i", symbol: "info.circle"))
        return menu
    }

    @objc private func openSelectionAction(_ s: Any?) { openSelection(newTab: false) }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        let hasSel = !targetItems.isEmpty
        // While typing in the path/filter/rename field, let text shortcuts (⌘⌫, ⌘↑, F2…) go to the text field.
        if window?.firstResponder is NSTextView, m.menu != nil, m.menu?.supermenu == nil || m.menu === NSApp.mainMenu?.item(withTitle: "Edit")?.submenu || m.menu === NSApp.mainMenu?.item(withTitle: "Go")?.submenu {
            switch m.action {
            case #selector(trashSelection), #selector(deletePermanently), #selector(renameSelection), #selector(duplicate),
                 #selector(goUp), #selector(copyPath), #selector(pasteMove), #selector(openSelectionAction):
                return false
            default: break
            }
        }
        switch m.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(duplicate), #selector(trashSelection), #selector(deletePermanently),
             #selector(renameSelection), #selector(compress), #selector(openSelectionAction), #selector(toggleQuickLook):
            return hasSel
        case #selector(paste(_:)), #selector(pasteMove): return !FileOps.clipboardURLs.isEmpty
        case #selector(goBack): return !history.isEmpty
        case #selector(goForward): return !future.isEmpty
        case #selector(toggleHidden): m.state = Config.shared.showHiddenFiles ? .on : .off; return true
        case #selector(toggleFoldersFirst): m.state = Config.shared.foldersFirst ? .on : .off; return true
        case #selector(togglePreviewPane): m.state = Config.shared.explorerPreview ? .on : .off; return true
        case #selector(toggleFolderSizes): m.state = Config.shared.explorerFolderSizes ? .on : .off; return true
        case #selector(viewAsList): m.state = isGrid ? .off : .on; return true
        case #selector(viewAsIcons): m.state = isGrid ? .on : .off; return true
        case #selector(biggerIcons), #selector(smallerIcons): return true
        default: return true
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undo }

    private func flash(_ s: String) {
        statusLeft.stringValue = "✓ " + s
        statusLeft.textColor = .systemGreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.statusLeft.textColor = .secondaryLabelColor; self?.updateStatus() }
    }

    private func alert(_ title: String, _ msg: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = msg
        if let w = window { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    // MARK: - Sidebar

    func reloadSidebar() {
        let h = NSHomeDirectory()
        let fm = FileManager.default
        var rows: [SidebarRow] = [.header("Quick Access")]
        func add(_ t: String, _ p: String, _ sym: String, pinned: Bool = false) {
            if fm.fileExists(atPath: p) {
                let img = Icons.symbol(sym, size: 14)
                rows.append(.item(title: t, path: p, icon: img, pinned: pinned))
            }
        }
        add("Home", h, "house")
        add("Desktop", h + "/Desktop", "menubar.dock.rectangle")
        add("Documents", h + "/Documents", "doc")
        add("Downloads", h + "/Downloads", "arrow.down.circle")
        add("Applications", "/Applications", "square.grid.3x3")
        add("iCloud Drive", h + "/Library/Mobile Documents/com~apple~CloudDocs", "icloud")
        add("Pictures", h + "/Pictures", "photo")
        add("Movies", h + "/Movies", "film")
        add("Music", h + "/Music", "music.note")
        if !Config.shared.pinnedFolders.isEmpty {
            rows.append(.header("Pinned"))
            for p in Config.shared.pinnedFolders { add((p as NSString).lastPathComponent, p, "pin", pinned: true) }
        }
        rows.append(.header("Locations"))
        add("Macintosh HD", "/", "internaldrive")
        let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
        for v in vols where v.path != "/" && v.path.hasPrefix("/Volumes/") {
            add((try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? v.lastPathComponent, v.path, "externaldrive")
        }
        add("Trash", h + "/.Trash", "trash")
        sidebarRows = rows
        sidebar.reloadData()
        if window != nil { updateChromeSidebarOnly() }
    }

    private func updateChromeSidebarOnly() {
        if let i = sidebarRows.firstIndex(where: { if case .item(_, let p, _, _) = $0 { return p == currentPath }; return false }) {
            sidebar.selectRowIndexes([i], byExtendingSelection: false)
        }
    }

    @objc private func sidebarClicked() {
        let r = sidebar.clickedRow
        guard r >= 0, case .item(_, let p, _, _) = sidebarRows[r] else { return }
        if NSEvent.modifierFlags.contains(.command) { openInNewTab(p) } else { navigate(to: p) }
    }

    private func sidebarMenu(_ row: Int) -> NSMenu? {
        guard row >= 0, case .item(_, let p, _, let pinned) = sidebarRows[row] else { return nil }
        let m = NSMenu()
        let open = NSMenuItem(title: "Open in New Tab", action: #selector(sidebarOpenTab(_:)), keyEquivalent: ""); open.target = self; open.representedObject = p
        let copy = NSMenuItem(title: "Copy Path", action: #selector(sidebarCopy(_:)), keyEquivalent: ""); copy.target = self; copy.representedObject = p
        m.addItem(open); m.addItem(copy)
        if pinned {
            let u = NSMenuItem(title: "Unpin", action: #selector(unpinFolder(_:)), keyEquivalent: ""); u.target = self; u.representedObject = p
            m.addItem(.separator()); m.addItem(u)
        }
        if p == NSHomeDirectory() + "/.Trash" {
            m.addItem(.separator())
            m.addItem(ClosureMenuItem(title: "Empty Trash…", key: "", mods: []) { TrashOps.emptyTrash() })
        }
        return m
    }
    @objc private func sidebarOpenTab(_ m: NSMenuItem) { if let p = m.representedObject as? String { openInNewTab(p) } }
    @objc private func sidebarCopy(_ m: NSMenuItem) { if let p = m.representedObject as? String { FileOps.copyText(p); flash("Copied “\(p)”") } }

    // MARK: - Table data source / delegate

    func numberOfRows(in tv: NSTableView) -> Int { tv === sidebar ? sidebarRows.count : items.count }

    func tableView(_ tv: NSTableView, isGroupRow row: Int) -> Bool {
        if tv === sidebar, case .header = sidebarRows[row] { return true }
        return false
    }

    func tableView(_ tv: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tv === sidebar, case .header = sidebarRows[row] { return false }
        return true
    }

    func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        if tv === sidebar { return sidebarCell(row) }
        guard let col, row < items.count else { return nil }
        let it = items[row]
        let id = col.identifier
        let cell = (tv.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? makeCell(id)
        switch id.rawValue {
        case "name":
            cell.textField?.stringValue = it.name
            cell.textField?.isEditable = false
            cell.imageView?.image = Icons.icon(name: it.name, path: it.path, isDir: it.isDir, isPackage: it.isPackage)
            cell.imageView?.alphaValue = it.isHidden ? 0.5 : 1
            cell.textField?.alphaValue = it.isHidden ? 0.6 : 1
            if FileOps.clipboardIsCut && FileOps.cutPaths.contains(it.path) { cell.imageView?.alphaValue = 0.4 }
        case "date": cell.textField?.stringValue = it.mtime > 0 ? Self.dateFmt.string(from: Date(timeIntervalSince1970: TimeInterval(it.mtime))) : ""
        case "kind": cell.textField?.stringValue = it.isLink ? "Alias → " + it.kind : it.kind
        case "size":
            if it.isFolder {
                if let s = FolderSizer.shared.cached(it.path), Config.shared.explorerFolderSizes {
                    cell.textField?.stringValue = FileOps.formatSize(s); cell.textField?.textColor = .secondaryLabelColor
                } else {
                    cell.textField?.stringValue = Config.shared.explorerFolderSizes && FolderSizer.shared.isPending(it.path) ? "…" : ""
                    cell.textField?.textColor = .tertiaryLabelColor
                }
            } else {
                cell.textField?.stringValue = FileOps.formatSize(it.size); cell.textField?.textColor = .secondaryLabelColor
            }
        case "folder": cell.textField?.stringValue = it.folder
        case "match": cell.textField?.stringValue = it.snippet
        default: break
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let c = NSTableCellView()
        c.identifier = id
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = id.rawValue == "folder" ? .byTruncatingHead : .byTruncatingMiddle
        tf.font = .systemFont(ofSize: 13)
        tf.translatesAutoresizingMaskIntoConstraints = false
        if id.rawValue != "name" { tf.textColor = .secondaryLabelColor }
        if id.rawValue == "size" { tf.alignment = .right; tf.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }
        c.addSubview(tf)
        c.textField = tf
        if id.rawValue == "name" {
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.imageScaling = .scaleProportionallyUpOrDown
            c.addSubview(iv)
            c.imageView = iv
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 18), iv.heightAnchor.constraint(equalToConstant: 18),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
            ])
        } else {
            tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    private func sidebarCell(_ row: Int) -> NSView {
        switch sidebarRows[row] {
        case .header(let t):
            let tf = NSTextField(labelWithString: t.uppercased())
            tf.font = .systemFont(ofSize: 10.5, weight: .semibold)
            tf.textColor = .tertiaryLabelColor
            return tf
        case .item(let title, _, let icon, _):
            let c = (sidebar.makeView(withIdentifier: .init("side"), owner: nil) as? NSTableCellView) ?? {
                let c = NSTableCellView(); c.identifier = .init("side")
                let iv = NSImageView(), tf = NSTextField(labelWithString: "")
                for v in [iv, tf] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
                tf.lineBreakMode = .byTruncatingTail
                iv.contentTintColor = .controlAccentColor
                c.imageView = iv; c.textField = tf
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4), iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 18),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6), tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                ])
                return c
            }()
            c.textField?.stringValue = title
            c.imageView?.image = icon
            return c
        }
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard (n.object as AnyObject?) === table else { return }
        syncGridFromTable()
        updateStatus()
        schedulePreview()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().reloadData() }
    }

    func tableView(_ tv: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard tv === table, let d = tv.sortDescriptors.first, let k = d.key else { return }
        sortKey = k; ascending = d.ascending
        applyView()
    }

    func tableView(_ tv: NSTableView, typeSelectStringFor col: NSTableColumn?, row: Int) -> String? {
        tv === table && col?.identifier.rawValue == "name" ? items[row].name : nil
    }

    // Drag out
    func tableView(_ tv: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        if tv === sidebar {
            if case .item(_, let p, _, _) = sidebarRows[row] { return URL(fileURLWithPath: p) as NSURL }
            return nil
        }
        return items[row].url as NSURL
    }

    // Drop in
    private func dropTarget(_ tv: NSTableView, row: Int, op: NSTableView.DropOperation) -> URL? {
        if tv === sidebar {
            guard row >= 0, row < sidebarRows.count, case .item(_, let p, _, _) = sidebarRows[row] else { return nil }
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        if op == .on, row >= 0, row < items.count, items[row].isFolder { return items[row].url }
        return searchResults == nil ? currentURL : nil
    }

    func tableView(_ tv: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        var r = row, o = op
        if tv === table {
            if !(op == .on && row >= 0 && row < items.count && items[row].isFolder) { tv.setDropRow(-1, dropOperation: .on); r = -1; o = .on }
        } else if op == .above { return [] }
        return dragOperation(info, dest: dropTarget(tv, row: r, op: o))
    }

    private func dragOperation(_ info: NSDraggingInfo, dest: URL?) -> NSDragOperation {
        guard let dest,
              let srcs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !srcs.isEmpty else { return [] }
        if srcs.contains(where: { $0.standardizedFileURL == dest.standardizedFileURL }) { return [] }
        if srcs.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == dest.standardizedFileURL }) { return [] }
        let mask = info.draggingSourceOperationMask
        if NSEvent.modifierFlags.contains(.option) && mask.contains(.copy) { return .copy }
        if NSEvent.modifierFlags.contains(.command) && (mask.contains(.move) || mask.contains(.generic)) { return .move }
        if FileOps.sameVolume(srcs[0], dest) && (mask.contains(.move) || mask.contains(.generic)) { return .move }
        return mask.contains(.copy) ? .copy : .move
    }

    func tableView(_ tv: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        guard let dest = dropTarget(tv, row: row, op: op),
              let srcs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return false }
        let o = dragOperation(info, dest: dest)
        guard !o.isEmpty else { return false }
        transfer(srcs, into: dest, move: o == .move)
        return true
    }

    // MARK: - Icon view data source / delegate

    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { isGrid ? items.count : 0 }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
        let gi = cv.makeItem(withIdentifier: FileGridItem.id, for: ip) as! FileGridItem
        guard ip.item < items.count else { return gi }
        let it = items[ip.item]
        let side = CGFloat(Config.shared.explorerIconSize)
        gi.setIconSize(side)
        gi.path = it.path
        gi.label.stringValue = it.name
        gi.label.isEditable = false
        gi.label.alphaValue = it.isHidden ? 0.6 : 1
        gi.dimmed = it.isHidden || (FileOps.clipboardIsCut && FileOps.cutPaths.contains(it.path))
        gi.view.toolTip = it.isFolder ? it.name : "\(it.name)\n\(it.kind) · \(FileOps.formatSize(it.size))"
        let px = Int(side)
        if Thumbs.wants(it), let img = Thumbs.cached(it, px) {
            gi.icon.image = img
        } else {
            gi.icon.image = Icons.icon(name: it.name, path: it.path, isDir: it.isDir, isPackage: it.isPackage)
            if Thumbs.wants(it) {
                let path = it.path
                gi.request = Thumbs.request(it, side: side, scale: window?.backingScaleFactor ?? 2) { [weak gi] img in
                    guard let gi, gi.path == path else { return }
                    gi.icon.image = img
                    gi.request = nil
                }
            }
        }
        return gi
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt ips: Set<IndexPath>) { gridSelectionChanged() }
    func collectionView(_ cv: NSCollectionView, didDeselectItemsAt ips: Set<IndexPath>) { gridSelectionChanged() }

    func collectionView(_ cv: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt ip: IndexPath) {
        if let gi = item as? FileGridItem, let r = gi.request { QLThumbnailGenerator.shared.cancel(r); gi.request = nil }
    }

    // drag out
    func collectionView(_ cv: NSCollectionView, canDragItemsAt ips: Set<IndexPath>, with event: NSEvent) -> Bool { renaming == nil }
    func collectionView(_ cv: NSCollectionView, pasteboardWriterForItemAt ip: IndexPath) -> NSPasteboardWriting? {
        ip.item < items.count ? items[ip.item].url as NSURL : nil
    }

    // drop in: onto a folder icon, or anywhere else = this folder
    private func gridDropTarget(_ ip: IndexPath?, _ op: NSCollectionView.DropOperation) -> URL? {
        if let ip, op == .on, ip.item < items.count, items[ip.item].isFolder { return items[ip.item].url }
        return searchResults == nil ? currentURL : nil
    }

    func collectionView(_ cv: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath ipp: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let ip = ipp.pointee as IndexPath
        let onFolder = op.pointee == .on && ip.item < items.count && items[ip.item].isFolder
        if !onFolder { op.pointee = .before }
        return dragOperation(info, dest: gridDropTarget(ip, op.pointee))
    }

    func collectionView(_ cv: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath ip: IndexPath,
                        dropOperation op: NSCollectionView.DropOperation) -> Bool {
        guard let dest = gridDropTarget(ip, op),
              let srcs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return false }
        let o = dragOperation(info, dest: dest)
        guard !o.isEmpty else { return false }
        transfer(srcs, into: dest, move: o == .move)
        return true
    }

    // MARK: - Batch rename

    private func batchRename(_ sel: [FileItem]) {
        guard let win = window else { return }
        // keep the on-screen order so numbering follows what you see
        let order = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.path, $0) })
        let sorted = sel.sorted { (order[$0.path] ?? 0) < (order[$1.path] ?? 0) }
        let ri = sorted.map { RenameItem(path: $0.path, isDir: $0.isDir && !$0.isPackage, mtime: $0.mtime) }
        BatchRenameSheet.present(on: win, items: ri) { [weak self] moves in self?.applyRenames(moves, actionName: "Rename \(moves.count) Items") }
    }

    private func applyRenames(_ moves: [(from: String, to: String)], actionName: String) {
        let r = BatchRename.perform(moves)
        if let e = r.error { alert("Couldn't rename", e + "\n\nNothing was changed."); return }
        guard !r.done.isEmpty else { return }
        let done = r.done
        undo.registerUndo(withTarget: self) { me in me.applyRenames(done.map { (from: $0.to, to: $0.from) }, actionName: actionName) }
        undo.setActionName(actionName)
        let map = Dictionary(done.map { ($0.from, $0.to) }, uniquingKeysWith: { a, _ in a })
        if searchResults != nil {
            searchResults = searchResults!.map { old in
                guard let to = map[old.path] else { return old }
                let n = (to as NSString).lastPathComponent
                return FileItem(name: n, path: to, isDir: old.isDir, isPackage: old.isPackage, isHidden: n.hasPrefix("."), isLink: old.isLink,
                                size: old.size, mtime: old.mtime, kind: Icons.kind(name: n, isDir: old.isDir, isPackage: old.isPackage),
                                key: Fold.foldBytes(n), folder: old.folder)
            }
            pendingSelect = Set(done.map { ($0.to as NSString).lastPathComponent })
            applyView()
        } else {
            pendingSelect = Set(done.map { ($0.to as NSString).lastPathComponent })
            load()
        }
        flash("Renamed \(done.count) item\(done.count == 1 ? "" : "s")  (⌘Z to undo)")
    }

    // MARK: - Window

    func windowDidBecomeKey(_ notification: Notification) { AppDelegate.shared.explorerDidNavigate(self) }

    func windowWillClose(_ notification: Notification) {
        preview.close()
        watcher?.cancel(); watcher = nil
        loadGen += 1; searchGen += 1
        AppDelegate.shared.explorerClosed(self)
    }
}

