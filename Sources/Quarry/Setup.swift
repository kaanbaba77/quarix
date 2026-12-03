import AppKit
import ServiceManagement
import ApplicationServices

/// First-run / "Setup…" window: shows live status of the three things Quarry needs and one button for each.
final class SetupWindow: NSWindowController, NSWindowDelegate {
    private static var shared: SetupWindow?
    private var timer: Timer?
    private var rows: [(icon: NSImageView, detail: NSTextField, button: NSButton)] = []
    private let loginCheck = NSButton(checkboxWithTitle: "Start \(AppInfo.name) automatically when you log in", target: nil, action: nil)

    static func show() {
        if shared == nil { shared = SetupWindow() }
        NSApp.activate(ignoringOtherApps: true)
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        shared?.refresh()
    }

    static var hasFullDiskAccess: Bool {
        let fd = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { Darwin.close(fd); return true }
        return false
    }

    /// True once Quarry can read every protected folder it indexes (via FDA or individual prompts).
    static var folderAccessOK: Bool { hasFullDiskAccess || (AppDelegate.shared.index?.waitingForPermission.isEmpty ?? false) }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "\(AppInfo.name) Setup"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self

        let appIcon = NSImageView(image: NSApp.applicationIconImage)
        appIcon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let title = NSTextField(labelWithString: "Welcome to \(AppInfo.name)")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let sub = NSTextField(wrappingLabelWithString: "A few quick steps. This window updates by itself as you go.")
        sub.textColor = .secondaryLabelColor
        let header = NSStackView(views: [appIcon, NSStackView(views: [title, sub])])
        (header.views[1] as! NSStackView).orientation = .vertical
        (header.views[1] as! NSStackView).alignment = .leading
        header.spacing = 14

        let steps: [(String, String, String, Selector)] = [
            ("lock.open", "Let \(AppInfo.name) see your files",
             "Add \(AppInfo.name) to Full Disk Access so Desktop, Documents, Downloads and iCloud are searchable — or click Allow on each prompt.",
             #selector(openPrivacy)),
            ("command", "Use ⌘Space for \(AppInfo.name)",
             "Turn off Spotlight's shortcut: Keyboard Shortcuts › Spotlight › uncheck “Show Spotlight search”. Until then ⌥Space works.",
             #selector(openKeyboard)),
            ("doc.on.clipboard", "Paste from clipboard history (optional)",
             "Allow \(AppInfo.name) under Accessibility so picking an item in ⌃⌘V pastes it straight into your app. Without it, the item is copied and you press ⌘V.",
             #selector(openAccessibility)),
        ]
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 18
        for (sym, head, body, action) in steps {
            let icon = NSImageView(image: Icons.symbol(sym, size: 20))
            icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
            let h = NSTextField(labelWithString: head); h.font = .systemFont(ofSize: 13, weight: .semibold)
            let d = NSTextField(wrappingLabelWithString: body); d.textColor = .secondaryLabelColor; d.preferredMaxLayoutWidth = 330
            let text = NSStackView(views: [h, d]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
            let b = NSButton(title: "Open Settings", target: self, action: action)
            b.bezelStyle = .rounded
            let row = NSStackView(views: [icon, text, NSView(), b])
            row.alignment = .top
            row.spacing = 12
            row.widthAnchor.constraint(equalToConstant: 510).isActive = true
            list.addArrangedSubview(row)
            rows.append((icon, d, b))
        }
        loginCheck.target = self
        loginCheck.action = #selector(toggleLogin)
        list.addArrangedSubview(loginCheck)

        let done = NSButton(title: "Done", target: self, action: #selector(closeIt))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        let tip = NSTextField(labelWithString: "Tip: ⌘Space to search · ⌥⌘E for the Explorer · ⌘/ for all shortcuts")
        tip.textColor = .tertiaryLabelColor
        tip.font = .systemFont(ofSize: 11)
        let footer = NSStackView(views: [tip, NSView(), done])

        let root = NSStackView(views: [header, list, footer])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 22
        root.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 20, right: 24)
        footer.widthAnchor.constraint(equalToConstant: 510).isActive = true
        w.contentView = root
        w.setContentSize(root.fittingSize)
        w.center()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func mark(_ i: Int, ok: Bool, okText: String) {
        let r = rows[i]
        r.icon.image = Icons.symbol(ok ? "checkmark.circle.fill" : ["lock.open", "command", "doc.on.clipboard"][i], size: 20)
        r.icon.contentTintColor = ok ? .systemGreen : .secondaryLabelColor
        r.button.isHidden = ok
        if ok { r.detail.stringValue = okText }
    }

    func refresh() {
        let fda = SetupWindow.hasFullDiskAccess
        let waiting = AppDelegate.shared.index?.waitingForPermission ?? []
        mark(0, ok: fda || waiting.isEmpty, okText: fda ? "Full Disk Access is on — everything in your home folder is searchable."
                                                     : "All indexed folders are readable.")
        if !fda && !waiting.isEmpty {
            AppDelegate.shared.index?.retryProtected()
        }
        let spotlightOff = !AppDelegate.shared.spotlightShortcutEnabled()
        mark(1, ok: spotlightOff, okText: "⌘Space now opens \(AppInfo.name).")
        if spotlightOff { AppDelegate.shared.refreshHotkeysIfNeeded() }
        mark(2, ok: AXIsProcessTrusted(), okText: "Picking a clipboard item pastes it directly.")
        loginCheck.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
    @objc private func openAccessibility() {
        // puts Quarry in the Accessibility list; you switch it on yourself
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openKeyboard() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change the login item"; a.informativeText = error.localizedDescription; a.runModal()
        }
        refresh()
    }
    @objc private func closeIt() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil
        SetupWindow.shared = nil
    }
}
