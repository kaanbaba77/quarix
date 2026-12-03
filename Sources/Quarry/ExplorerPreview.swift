import AppKit
import Quartz
import PDFKit
import ImageIO
import Core

/// Windows-style Preview pane (⇧⌘P): a live, scrollable Quick Look view of the selected document
/// (PDF, Word/Pages/Keynote, spreadsheets, images, video, code…) with its details underneath.
final class ExplorerPreview: NSView {
    private let ql: QLPreviewView
    private let placeholder = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let grid = NSGridView()
    private let hint = NSTextField(labelWithString: "")
    private var current: [String] = []
    private var detailWork: DispatchWorkItem?
    private static let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()

    override init(frame: NSRect) {
        ql = QLPreviewView(frame: .zero, style: .normal)!
        super.init(frame: frame)
        ql.autostarts = false
        ql.shouldCloseWithWindow = true
        placeholder.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.alignment = .center
        title.maximumNumberOfLines = 3
        title.lineBreakMode = .byTruncatingMiddle
        hint.stringValue = "Select a file to preview it"
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center
        grid.rowSpacing = 4
        grid.columnSpacing = 8
        let sep = NSBox(); sep.boxType = .separator
        for v in [ql, placeholder, title, grid, hint, sep] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            ql.topAnchor.constraint(equalTo: topAnchor),
            ql.leadingAnchor.constraint(equalTo: leadingAnchor),
            ql.trailingAnchor.constraint(equalTo: trailingAnchor),
            ql.bottomAnchor.constraint(equalTo: sep.topAnchor),
            placeholder.centerXAnchor.constraint(equalTo: ql.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: ql.centerYAnchor),
            placeholder.widthAnchor.constraint(equalToConstant: 128),
            placeholder.heightAnchor.constraint(equalToConstant: 128),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        // the preview takes the space; details keep their natural height
        grid.setContentHuggingPriority(.required, for: .vertical)
        title.setContentHuggingPriority(.required, for: .vertical)
        show([])
    }
    required init?(coder: NSCoder) { fatalError() }

    func close() { ql.close() }

    private func setRows(_ rows: [(String, String)]) {
        while grid.numberOfRows > 0 {
            let row = grid.row(at: 0)
            for c in 0..<row.numberOfCells { row.cell(at: c).contentView?.removeFromSuperview() }
            grid.removeRow(at: 0)
        }
        for (k, v) in rows {
            let kl = NSTextField(labelWithString: k); kl.font = .systemFont(ofSize: 11); kl.textColor = .tertiaryLabelColor; kl.alignment = .right
            let vl = NSTextField(labelWithString: v); vl.font = .systemFont(ofSize: 11); vl.textColor = .secondaryLabelColor
            vl.lineBreakMode = .byTruncatingMiddle
            vl.isSelectable = true
            vl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [kl, vl])
        }
        if grid.numberOfColumns > 0 { grid.column(at: 0).xPlacement = .trailing }
    }

    /// `folderSize` gives the background-computed size for folders (if known yet).
    func show(_ items: [FileItem], folderSize: ((String) -> Int64?)? = nil) {
        let paths = items.map(\.path)
        guard paths != current else {
            if items.contains(where: \.isFolder) { refreshDetails(items, folderSize: folderSize) }   // a folder size arrived
            return
        }
        current = paths
        detailWork?.cancel()
        let empty = items.isEmpty
        hint.isHidden = !empty
        title.isHidden = empty
        grid.isHidden = empty
        guard let first = items.first else { ql.previewItem = nil; ql.isHidden = true; placeholder.isHidden = true; setRows([]); return }
        if items.count > 1 {
            ql.previewItem = nil; ql.isHidden = true
            placeholder.isHidden = false
            placeholder.image = Icons.symbol("square.stack.3d.up", size: 72)
            placeholder.contentTintColor = .tertiaryLabelColor
        } else if first.isFolder {
            ql.previewItem = nil; ql.isHidden = true
            placeholder.isHidden = false
            placeholder.contentTintColor = nil
            placeholder.image = Icons.icon(name: first.name, path: first.path, isDir: true, isPackage: false)
        } else {
            placeholder.isHidden = true
            ql.isHidden = false
            ql.previewItem = first.url as NSURL
        }
        refreshDetails(items, folderSize: folderSize)
    }

    private func refreshDetails(_ items: [FileItem], folderSize: ((String) -> Int64?)?) {
        guard let first = items.first else { return }
        if items.count > 1 {
            title.stringValue = "\(items.count) items selected"
            var bytes: Int64 = 0, unknown = 0
            for i in items { if i.isFolder { if let s = folderSize?(i.path) { bytes += s } else { unknown += 1 } } else { bytes += i.size } }
            let folders = items.filter(\.isFolder).count
            var rows: [(String, String)] = [("Size", FileOps.formatSize(bytes) + (unknown > 0 ? " +" : ""))]
            if folders > 0 { rows.append(("Contains", "\(items.count - folders) files, \(folders) folders")) }
            setRows(rows)
            return
        }
        title.stringValue = first.name
        let attrs = try? FileManager.default.attributesOfItem(atPath: first.path)
        let created = (attrs?[.creationDate] as? Date).map { Self.dateFmt.string(from: $0) } ?? "—"
        let modified = Self.dateFmt.string(from: Date(timeIntervalSince1970: TimeInterval(first.mtime)))
        var size = first.isFolder ? (folderSize?(first.path).map(FileOps.formatSize) ?? "Calculating…") : FileOps.formatSize(first.size)
        if !first.isFolder { size += "  (\(first.size.formatted()) bytes)" }
        var rows: [(String, String)] = [("Kind", first.kind), ("Size", size), ("Modified", modified), ("Created", created)]
        setRows(rows)
        // slower details (pages, dimensions, item count) off the main thread
        let path = first.path, isFolder = first.isFolder, ext = Icons.ext(of: first.name)
        let w = DispatchWorkItem { [weak self] in
            var extra: [(String, String)] = []
            if isFolder {
                let all = DirLister.list(path) ?? []
                let vis = all.filter { !$0.isHidden }.count
                extra.append(("Contains", "\(vis.formatted()) item\(vis == 1 ? "" : "s")" + (all.count > vis ? " (+\(all.count - vis) hidden)" : "")))
            } else if ext == "pdf", let doc = PDFDocument(url: URL(fileURLWithPath: path)) {
                extra.append(("Pages", "\(doc.pageCount)"))
                if let t = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !t.isEmpty { extra.append(("Title", t)) }
                if let a = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, !a.isEmpty { extra.append(("Author", a)) }
            } else if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                      CGImageSourceGetCount(src) > 0,
                      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int {
                extra.append(("Dimensions", "\(pw) × \(ph)"))
            }
            DispatchQueue.main.async {
                guard let self, self.current == [path] else { return }
                rows.insert(contentsOf: extra, at: 2)
                self.setRows(rows)
            }
        }
        detailWork = w
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05, execute: w)
    }
}
