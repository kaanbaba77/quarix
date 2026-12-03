import AppKit
import Core

/// Empty Trash done the way Finder does it: ask Finder over Apple Events. This works without Full Disk Access
/// (only a one-time "Quarix wants to control Finder" prompt), and it also clears iCloud/external-drive trash
/// and locked items. If Apple Events are refused, it falls back to deleting ~/.Trash directly when readable.
enum TrashOps {
    enum OSAResult { case ok(String), failed(code: Int, message: String) }

    /// Runs AppleScript in a child osascript process (off the main thread; TCC attributes it to Quarix).
    static func osascript(_ source: String, completion: @escaping (OSAResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", source]
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            do { try p.run() } catch {
                DispatchQueue.main.async { completion(.failed(code: -1, message: error.localizedDescription)) }; return
            }
            let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            p.waitUntilExit()
            let result: OSAResult
            if p.terminationStatus == 0 { result = .ok(o) }
            else {
                // "... execution error: Not authorized to send Apple events to Finder. (-1743)"
                var code = -1
                if let open = e.lastIndex(of: "("), let close = e.lastIndex(of: ")"), open < close,
                   let n = Int(e[e.index(after: open)..<close]) { code = n }
                result = .failed(code: code, message: e)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func emptyTrash() {
        osascript("tell application \"Finder\" to count items of trash") { r in
            switch r {
            case .ok(let s):
                let n = Int(s) ?? 0
                if n == 0 { Toast.show("The Trash is already empty", symbol: "trash"); return }
                confirmAndEmpty(count: n)
            case .failed(let code, _) where code == -1743 || code == -10004:
                notAuthorized()
            case .failed:
                fallbackDirect()
            }
        }
    }

    private static func confirmAndEmpty(count n: Int) {
        let a = NSAlert()
        a.messageText = "Permanently erase \(n) item\(n == 1 ? "" : "s") in the Trash?"
        a.informativeText = "You can't undo this action."
        a.alertStyle = .warning
        a.addButton(withTitle: "Empty Trash"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Toast.show("Emptying Trash…", symbol: "trash", sticky: true)
        osascript("tell application \"Finder\" to empty trash") { r in
            switch r {
            case .ok:
                Toast.show("Trash emptied", symbol: "checkmark.circle.fill")
            case .failed(let code, let msg):
                Toast.hide()
                if code == -1743 || code == -10004 { notAuthorized(); return }
                let b = NSAlert()
                b.messageText = "The Trash couldn't be fully emptied"
                b.informativeText = (msg.isEmpty ? "Error \(code)" : msg) + "\n\nSome items may be in use or locked."
                NSApp.activate(ignoringOtherApps: true)
                b.runModal()
            }
        }
    }

    private static func notAuthorized() {
        let a = NSAlert()
        a.messageText = "\(AppInfo.name) needs permission to empty the Trash"
        a.informativeText = """
        macOS blocked Quarix from asking Finder to empty the Trash.
        Turn on Finder under Quarix in System Settings › Privacy & Security › Automation, then try again.
        (Or give Quarix Full Disk Access and it can empty ~/.Trash directly.)
        """
        a.addButton(withTitle: "Open Automation Settings")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
        }
    }

    /// Finder unavailable: delete ~/.Trash contents ourselves (needs Full Disk Access to read that folder).
    private static func fallbackDirect() {
        let trash = NSHomeDirectory() + "/.Trash"
        guard let items = DirLister.list(trash) else {
            let a = NSAlert()
            a.messageText = "\(AppInfo.name) can't open the Trash"
            a.informativeText = "macOS protects the Trash folder. Give \(AppInfo.name) Full Disk Access (Setup…) or allow it to control Finder, then try again."
            a.addButton(withTitle: "Open Setup"); a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn { SetupWindow.show() }
            return
        }
        let visible = items.filter { $0.name != ".DS_Store" }
        if visible.isEmpty { Toast.show("The Trash is already empty", symbol: "trash"); return }
        let a = NSAlert()
        a.messageText = "Permanently erase \(visible.count) item\(visible.count == 1 ? "" : "s") in the Trash?"
        a.informativeText = "You can't undo this action."
        a.alertStyle = .warning
        a.addButton(withTitle: "Empty Trash"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var failed: [String] = []
            for e in items {
                let p = trash + "/" + e.name
                do { try FileManager.default.removeItem(atPath: p) }
                catch {
                    // locked / read-only items (e.g. inside .app bundles): unlock and retry
                    _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+w", p]).waitUntilExit()
                    _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/chflags"), arguments: ["-R", "nouchg", p]).waitUntilExit()
                    if (try? FileManager.default.removeItem(atPath: p)) == nil, e.name != ".DS_Store" { failed.append(e.name) }
                }
            }
            DispatchQueue.main.async {
                if failed.isEmpty { Toast.show("Trash emptied", symbol: "checkmark.circle.fill"); return }
                let b = NSAlert()
                b.messageText = "\(failed.count) item\(failed.count == 1 ? "" : "s") couldn't be erased"
                b.informativeText = failed.prefix(8).joined(separator: "\n")
                NSApp.activate(ignoringOtherApps: true)
                b.runModal()
            }
        }
    }
}

/// Small, non-blocking HUD message ("Trash emptied ✓") near the top of the active screen.
enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, symbol: String, sticky: Bool = false) {
        hideWork?.cancel()
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel = p
            return p
        }()
        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.maskImage = LauncherController.roundedMask(radius: 12)
        let icon = NSImageView(image: Icons.symbol(symbol, size: 16, weight: .semibold))
        icon.contentTintColor = symbol.contains("checkmark") ? .systemGreen : .secondaryLabelColor
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: bg.topAnchor), stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)])
        p.contentView = bg
        let size = stack.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - vf.height * 0.12 - size.height, width: size.width, height: size.height), display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        if !sticky {
            let w = DispatchWorkItem { hide() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: w)
        }
    }

    static func hide() {
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }
}
