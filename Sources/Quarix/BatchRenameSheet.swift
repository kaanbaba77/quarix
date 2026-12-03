import AppKit
import Core

/// "Rename N Items…" sheet (F2 with several files selected): find & replace (with regex), numbered patterns,
/// prefix/suffix and case changes, with a live before → after preview. Problems (duplicates, existing files,
/// invalid names) are shown per row and block the rename.
final class BatchRenameSheet: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var open: [BatchRenameSheet] = []
    private let items: [RenameItem]
    private let completion: ([(from: String, to: String)]) -> Void
    private var rule = RenameRule()
    private var newNames: [String] = []
    private var problems: [String?] = []

    private let mode = NSPopUpButton()
    private let findField = NSTextField(), replaceField = NSTextField()
    private let regexCheck = NSButton(checkboxWithTitle: "Regular expression", target: nil, action: nil)
    private let caseCheck = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil)
    private let extCheck = NSButton(checkboxWithTitle: "Include extension", target: nil, action: nil)
    private let patternField = NSTextField(), startField = NSTextField()
    private let prefixField = NSTextField(), suffixField = NSTextField()
    private let casePopup = NSPopUpButton()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let renameBtn = NSButton(title: "Rename", target: nil, action: nil)
    private var groups: [NSView] = []   // one options row per mode

    static func present(on win: NSWindow, items: [RenameItem], completion: @escaping ([(from: String, to: String)]) -> Void) {
        let s = BatchRenameSheet(items, completion)
        open.append(s)
        win.beginSheet(s.window!) { _ in open.removeAll { $0 === s } }
        s.window?.makeFirstResponder(s.firstField)
    }

    private init(_ items: [RenameItem], _ completion: @escaping ([(from: String, to: String)]) -> Void) {
        self.items = items
        self.completion = completion
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.minSize = NSSize(width: 560, height: 420)
        super.init(window: w)
        let d = UserDefaults.standard
        rule.mode = RenameRule.Mode(rawValue: d.integer(forKey: "BatchRenameMode")) ?? .replace
        rule.regex = d.bool(forKey: "BatchRenameRegex")
        rule.matchCase = d.bool(forKey: "BatchRenameMatchCase")
        rule.pattern = d.string(forKey: "BatchRenamePattern") ?? "{name} ###"
        build()
        recompute()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var firstField: NSView {
        switch rule.mode { case .replace: return findField; case .pattern: return patternField; case .affix: return prefixField; case .changeCase: return casePopup }
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s); l.alignment = .right; l.textColor = .secondaryLabelColor
        l.widthAnchor.constraint(equalToConstant: 92).isActive = true
        return l
    }
    private func field(_ f: NSTextField, _ placeholder: String, _ value: String = "") {
        f.placeholderString = placeholder
        f.stringValue = value
        f.delegate = self
        f.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }
    private func row(_ v: [NSView]) -> NSStackView { let s = NSStackView(views: v); s.spacing = 8; return s }
    private func help(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s); l.font = .systemFont(ofSize: 11); l.textColor = .tertiaryLabelColor; return l
    }

    private func build() {
        guard let w = window else { return }
        let title = NSTextField(labelWithString: "Rename \(items.count) items")
        title.font = .systemFont(ofSize: 15, weight: .semibold)

        mode.addItems(withTitles: ["Find and replace", "Rename with a pattern (numbers, dates)", "Add text before / after", "Change case"])
        mode.selectItem(at: rule.mode.rawValue)
        mode.target = self; mode.action = #selector(changed)

        field(findField, "Text to find")
        field(replaceField, "Replace with (leave empty to remove)")
        for c in [regexCheck, caseCheck, extCheck] { c.target = self; c.action = #selector(changed) }
        regexCheck.state = rule.regex ? .on : .off
        caseCheck.state = rule.matchCase ? .on : .off
        let replaceGroup = NSStackView(views: [
            row([label("Find"), findField]),
            row([label("Replace with"), replaceField]),
            row([label(""), regexCheck, caseCheck, extCheck]),
            row([label(""), help("Regular expressions can use groups: find (\\d+)-(\\d+), replace with $2-$1.")]),
        ])

        field(patternField, "e.g. Holiday ###", rule.pattern)
        field(startField, "1", "1")
        startField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let patternGroup = NSStackView(views: [
            row([label("New name"), patternField, NSTextField(labelWithString: "start at"), startField]),
            row([label(""), help("# is a number (### gives 001, 002…) · {name} the current name · {date} date modified · {folder} the folder name. The extension is kept.")]),
        ])

        field(prefixField, "Text to add at the start")
        field(suffixField, "Text to add at the end (before the extension)")
        let affixGroup = NSStackView(views: [row([label("Before"), prefixField]), row([label("After"), suffixField])])

        casePopup.addItems(withTitles: ["lowercase", "UPPERCASE", "Title Case", "Sentence case"])
        casePopup.target = self; casePopup.action = #selector(changed)
        let extCheck2 = NSButton(checkboxWithTitle: "Include extension", target: self, action: #selector(extToggled(_:)))
        let caseGroup = NSStackView(views: [row([label("Change to"), casePopup, extCheck2, NSView()])])

        groups = [replaceGroup, patternGroup, affixGroup, caseGroup]
        for g in groups { (g as! NSStackView).orientation = .vertical; (g as! NSStackView).alignment = .leading; (g as! NSStackView).spacing = 8 }
        for g in groups { for r in (g as! NSStackView).arrangedSubviews { r.widthAnchor.constraint(equalTo: g.widthAnchor).isActive = true } }

        // preview table
        for (id, t) in [("old", "Current name"), ("new", "New name")] {
            let c = NSTableColumn(identifier: .init(id)); c.title = t; c.width = 300; table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 20
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelIt))
        cancel.keyEquivalent = "\u{1b}"
        renameBtn.target = self; renameBtn.action = #selector(apply)
        renameBtn.keyEquivalent = "\r"
        renameBtn.bezelColor = .controlAccentColor
        let buttons = NSStackView(views: [status, NSView(), cancel, renameBtn])

        let root = NSStackView(views: [title, row([label("Method"), mode, NSView()])] + groups + [scroll, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        for v in root.arrangedSubviews where v !== title { v.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        w.contentView = root
        showGroup()
    }

    private func showGroup() {
        for (i, g) in groups.enumerated() { g.isHidden = i != rule.mode.rawValue }
    }

    @objc private func extToggled(_ b: NSButton) { extCheck.state = b.state; changed() }

    @objc private func changed() {
        let m = RenameRule.Mode(rawValue: mode.indexOfSelectedItem) ?? .replace
        let switched = m != rule.mode
        rule.mode = m
        showGroup()
        if switched { window?.makeFirstResponder(firstField) }
        recompute()
    }

    func controlTextDidChange(_ obj: Notification) { recompute() }

    private func recompute() {
        rule.find = findField.stringValue
        rule.replacement = replaceField.stringValue
        rule.regex = regexCheck.state == .on
        rule.matchCase = caseCheck.state == .on
        rule.includeExtension = extCheck.state == .on
        rule.pattern = patternField.stringValue
        rule.start = Int(startField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1
        rule.prefix = prefixField.stringValue
        rule.suffix = suffixField.stringValue
        rule.caseStyle = RenameRule.Case(rawValue: casePopup.indexOfSelectedItem) ?? .lower
        let (names, err) = BatchRename.newNames(rule, for: items)
        newNames = names
        problems = BatchRename.validate(items, names) { FileManager.default.fileExists(atPath: $0) }
        table.reloadData()
        let changes = zip(items, names).filter { $0.name != $1 }.count
        let bad = problems.compactMap { $0 }
        if let err {
            status.stringValue = "⚠︎ " + err; status.textColor = .systemRed
        } else if !bad.isEmpty {
            let kinds = Array(Set(bad)).sorted().joined(separator: ", ")
            status.stringValue = "⚠︎ \(bad.count) problem\(bad.count == 1 ? "" : "s"): \(kinds)"; status.textColor = .systemRed
        } else {
            status.stringValue = changes == 0 ? "No names change yet" : "\(changes) of \(items.count) will be renamed · ⌘Z undoes it"
            status.textColor = .secondaryLabelColor
        }
        renameBtn.isEnabled = err == nil && bad.isEmpty && changes > 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let id = col?.identifier ?? .init("old")
        let tf = (tv.makeView(withIdentifier: id, owner: nil) as? NSTextField) ?? {
            let t = NSTextField(labelWithString: ""); t.identifier = id; t.lineBreakMode = .byTruncatingMiddle
            t.font = .systemFont(ofSize: 12); return t
        }()
        let old = items[row].name
        if id.rawValue == "old" {
            tf.stringValue = old; tf.textColor = .secondaryLabelColor; tf.toolTip = items[row].path
        } else {
            let n = row < newNames.count ? newNames[row] : old
            if let p = row < problems.count ? problems[row] : nil {
                tf.stringValue = n + "   ⚠︎ " + p; tf.textColor = .systemRed; tf.toolTip = p
            } else {
                tf.stringValue = n; tf.textColor = n == old ? .tertiaryLabelColor : .labelColor; tf.toolTip = nil
            }
            tf.font = .systemFont(ofSize: 12, weight: n == old ? .regular : .medium)
        }
        return tf
    }

    @objc private func cancelIt() { end() }

    @objc private func apply() {
        recompute()
        guard renameBtn.isEnabled else { NSSound.beep(); return }
        let d = UserDefaults.standard
        d.set(rule.mode.rawValue, forKey: "BatchRenameMode")
        d.set(rule.regex, forKey: "BatchRenameRegex")
        d.set(rule.matchCase, forKey: "BatchRenameMatchCase")
        d.set(rule.pattern, forKey: "BatchRenamePattern")
        let moves = zip(items, newNames).filter { $0.name != $1 }.map { (from: $0.path, to: $0.parent + "/" + $1) }
        end()
        completion(moves)
    }

    private func end() {
        guard let w = window, let parent = w.sheetParent else { window?.close(); return }
        parent.endSheet(w)
    }
}
