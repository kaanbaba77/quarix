import AppKit
import Quartz
import QuickLookThumbnailing
import Core

/// Icon / thumbnail view for the Explorer (⌘2), like Windows' "Large icons".
/// Shares the list's data and selection; thumbnails are made in the background and cached.
final class FileGridView: NSCollectionView {
    weak var ctrl: ExplorerWindowController?
    /// Item under the last right-click (like NSTableView.clickedRow); cleared by the next click or key.
    var clickedIndex = -1
    private var typeAhead = ""
    private var typeAheadAt = Date.distantPast
    private var pinch: CGFloat = 0

    override func keyDown(with e: NSEvent) {
        clickedIndex = -1
        if let c = ctrl, c.handleFileKey(e) { return }
        let m = e.modifierFlags.intersection([.command, .option, .control])
        if m.isEmpty, let s = e.characters, s.count == 1, let ch = s.unicodeScalars.first,
           CharacterSet.alphanumerics.union(.punctuationCharacters).union(.whitespaces).contains(ch), !(s == " " && typeAhead.isEmpty) {
            // type-to-select, like the list
            if Date().timeIntervalSince(typeAheadAt) > 1 { typeAhead = "" }
            typeAhead += s; typeAheadAt = Date()
            ctrl?.typeSelect(typeAhead)
            return
        }
        super.keyDown(with: e)
    }

    override func mouseDown(with e: NSEvent) {
        clickedIndex = -1
        window?.makeFirstResponder(self)
        let ip = indexPathForItem(at: convert(e.locationInWindow, from: nil))
        super.mouseDown(with: e)
        if e.clickCount == 2, let ip { ctrl?.gridDoubleClicked(ip.item, newTab: e.modifierFlags.contains(.command)) }
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        let ip = indexPathForItem(at: convert(e.locationInWindow, from: nil))
        if let ip {
            if !selectionIndexPaths.contains(ip) { selectionIndexPaths = [ip]; ctrl?.gridSelectionChanged() }
        } else if !selectionIndexPaths.isEmpty { deselectAll(nil); ctrl?.gridSelectionChanged() }
        window?.makeFirstResponder(self)
        clickedIndex = ip?.item ?? -1
        return ctrl?.contextMenu(forRow: clickedIndex)
    }

    override func selectAll(_ sender: Any?) { super.selectAll(sender); ctrl?.gridSelectionChanged() }
    override func deselectAll(_ sender: Any?) { super.deselectAll(sender); ctrl?.gridSelectionChanged() }

    // ⌘-scroll and pinch change the icon size
    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command), e.scrollingDeltaY != 0 {
            pinch += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.3)
            if abs(pinch) >= 1 { ctrl?.zoomIcons(pinch > 0 ? 1 : -1); pinch = 0 }
            return
        }
        super.scrollWheel(with: e)
    }
    override func magnify(with e: NSEvent) {
        pinch += e.magnification * 4
        if abs(pinch) >= 1 { ctrl?.zoomIcons(pinch > 0 ? 1 : -1); pinch = 0 }
    }

    // Quick Look
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = ctrl; panel.delegate = ctrl }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }

    override func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .move, .generic]
    }
}

final class FileGridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("grid")
    let icon = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
    private let iconBG = NSView()
    private var iconH: NSLayoutConstraint!
    var path = ""
    var request: QLThumbnailGenerator.Request?
    var dimmed = false { didSet { icon.alphaValue = dimmed ? 0.45 : 1 } }

    override func loadView() {
        let v = NSView()
        iconBG.wantsLayer = true
        iconBG.layer?.cornerRadius = 8
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.shadowOpacity = 0       // set per thumbnail
        label.alignment = .center
        label.font = .systemFont(ofSize: 12)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.wantsLayer = true
        label.layer?.cornerRadius = 4
        for s in [iconBG, icon, label] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        iconH = icon.heightAnchor.constraint(equalToConstant: 96)
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            icon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            iconH, icon.widthAnchor.constraint(equalTo: icon.heightAnchor),
            iconBG.topAnchor.constraint(equalTo: icon.topAnchor, constant: -4),
            iconBG.bottomAnchor.constraint(equalTo: icon.bottomAnchor, constant: 4),
            iconBG.leadingAnchor.constraint(equalTo: icon.leadingAnchor, constant: -4),
            iconBG.trailingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 6),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
        ])
        view = v
        imageView = icon
        textField = label
    }

    func setIconSize(_ s: CGFloat) { if iconH.constant != s { iconH.constant = s } }

    override var isSelected: Bool { didSet { updateHighlight() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateHighlight() } }

    private func updateHighlight() {
        let on = isSelected || highlightState == .forSelection
        let drop = highlightState == .asDropTarget
        iconBG.layer?.backgroundColor = on || drop ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : nil
        let key = view.window?.isKeyWindow == true && view.window?.firstResponder === collectionView
        label.layer?.backgroundColor = on ? (key ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).cgColor : nil
        label.textColor = on && key ? .alternateSelectedControlTextColor : .labelColor
    }

    func refreshHighlight() { updateHighlight() }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let r = request { QLThumbnailGenerator.shared.cancel(r); request = nil }
        path = ""
        icon.image = nil
        label.isEditable = false
        dimmed = false
    }
}

/// Thumbnail cache shared by all Explorer windows (keyed by path + mtime + size).
enum Thumbs {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 3000; c.totalCostLimit = 96 << 20; return c }()
    /// File types that never have a real thumbnail (keeps us from asking Quick Look thousands of times).
    private static let skip: Set<String> = ["", "app", "dmg", "pkg", "zip", "gz", "tgz", "tar", "7z", "rar", "iso", "dylib", "o", "a",
                                            "bin", "dat", "db", "sqlite", "lock", "pyc", "class", "exe", "dll", "so"]

    static func key(_ it: FileItem, _ px: Int) -> NSString { "\(it.path)|\(it.mtime)|\(it.size)|\(px)" as NSString }
    static func cached(_ it: FileItem, _ px: Int) -> NSImage? { cache.object(forKey: key(it, px)) }
    static func wants(_ it: FileItem) -> Bool { !it.isDir && it.size > 0 && !skip.contains(Icons.ext(of: it.name)) }

    /// Called when the last Explorer window closes.
    static func clear() { cache.removeAllObjects() }

    static func request(_ it: FileItem, side: CGFloat, scale: CGFloat, done: @escaping (NSImage) -> Void) -> QLThumbnailGenerator.Request {
        let px = Int(side)
        let k = key(it, px)
        let req = QLThumbnailGenerator.Request(fileAt: it.url, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let rep else { return }
            let img = rep.nsImage
            cache.setObject(img, forKey: k, cost: rep.cgImage.bytesPerRow * rep.cgImage.height)
            DispatchQueue.main.async { done(img) }
        }
        return req
    }
}
