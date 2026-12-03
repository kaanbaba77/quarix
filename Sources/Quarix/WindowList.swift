import AppKit
import ApplicationServices

/// All open windows across apps, most recently used first (like ⌘Tab, but per window).
/// Window titles and switching to a specific window need Accessibility; without it each app is one entry.
struct WinInfo {
    let pid: pid_t
    let appName: String
    let appPath: String?
    let title: String
    let minimized: Bool
    let appHidden: Bool
    let onOtherDesktop: Bool
    let frame: CGRect
    let windowCount: Int        // app-level entries (no Accessibility)
    var rank = 0                // lower = more recently used
    fileprivate var ax: AXUIElement?
    fileprivate var window: NSWindow?   // Quarix's own Explorer windows
    var isAppEntry: Bool { ax == nil && window == nil }
}

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ el: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum WindowList {
    static var canSeeWindows: Bool { AXIsProcessTrusted() }

    /// Call off the main thread: asking slow apps for their windows can take a moment.
    static func list() -> [WinInfo] {
        let own = getpid()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
        // front-to-back order of the windows on this desktop
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var zOrder: [CGWindowID: Int] = [:]
        var appOrder: [pid_t: Int] = [:]
        for (i, w) in onScreen.enumerated() where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let id = w[kCGWindowNumber as String] as? CGWindowID { zOrder[id] = i }
            if let p = w[kCGWindowOwnerPID as String] as? pid_t, appOrder[p] == nil { appOrder[p] = i }
        }
        guard canSeeWindows else { return appEntries(apps, onScreen: onScreen, appOrder: appOrder) }

        var out: [(WinInfo, Int)] = []
        for app in apps {
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
                  let wins = ref as? [AXUIElement] else { continue }
            for w in wins {
                guard string(w, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String) else { continue }
                var id: CGWindowID = 0
                _ = _AXUIElementGetWindow(w, &id)
                let minimized = bool(w, kAXMinimizedAttribute)
                let z = zOrder[id]
                // visible windows by stacking order, then other desktops, hidden apps, minimized last
                let rank = z ?? (minimized ? 30_000 : app.isHidden ? 20_000 : 10_000) + (appOrder[pid] ?? 999)
                let info = WinInfo(pid: pid, appName: app.localizedName ?? "App", appPath: app.bundleURL?.path,
                                   title: string(w, kAXTitleAttribute) ?? "", minimized: minimized, appHidden: app.isHidden,
                                   onOtherDesktop: z == nil && !minimized && !app.isHidden, frame: frame(w), windowCount: 1,
                                   rank: rank, ax: w)
                out.append((info, rank))
            }
        }
        return out.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private static func appEntries(_ apps: [NSRunningApplication], onScreen: [[String: Any]], appOrder: [pid_t: Int]) -> [WinInfo] {
        var counts: [pid_t: Int] = [:]
        for w in onScreen where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let p = w[kCGWindowOwnerPID as String] as? pid_t { counts[p, default: 0] += 1 }
        }
        return apps.map { a in
            WinInfo(pid: a.processIdentifier, appName: a.localizedName ?? "App", appPath: a.bundleURL?.path, title: "",
                    minimized: false, appHidden: a.isHidden, onOtherDesktop: false, frame: .zero,
                    windowCount: counts[a.processIdentifier] ?? 0, rank: appOrder[a.processIdentifier] ?? 9999)
        }.sorted { ($0.rank, $0.appName) < ($1.rank, $1.appName) }
    }

    /// Quarix's own Explorer windows (main thread).
    static func ownWindows(_ windows: [NSWindow]) -> [WinInfo] {
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var z: [CGWindowID: Int] = [:]
        for (i, w) in onScreen.enumerated() { if let id = w[kCGWindowNumber as String] as? CGWindowID { z[id] = i } }
        return windows.map { w in
            WinInfo(pid: getpid(), appName: "\(AppInfo.name) Explorer", appPath: Bundle.main.bundlePath, title: w.title,
                    minimized: w.isMiniaturized, appHidden: NSApp.isHidden, onOtherDesktop: !w.isOnActiveSpace,
                    frame: w.frame, windowCount: 1,
                    rank: z[CGWindowID(w.windowNumber)] ?? (w.isMiniaturized ? 30_000 : 10_000), window: w)
        }
    }

    // MARK: actions

    static func focus(_ w: WinInfo) {
        if let win = w.window {
            NSApp.setActivationPolicy(.regular)
            if win.isMiniaturized { win.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }
        guard let app = NSRunningApplication(processIdentifier: w.pid) else { return }
        if app.isHidden { app.unhide() }
        if let ax = w.ax {
            if w.minimized { AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
        app.activate()
    }

    static func minimize(_ w: WinInfo) {
        if let win = w.window { win.miniaturize(nil); return }
        guard let ax = w.ax else { return }
        AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    static func close(_ w: WinInfo) {
        if let win = w.window { win.performClose(nil); return }
        guard let ax = w.ax else { return }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXCloseButtonAttribute as CFString, &ref) == .success, let b = ref {
            AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
        }
    }

    // MARK: AX helpers

    private static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func bool(_ el: AXUIElement, _ attr: String) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return false }
        return (ref as? Bool) ?? false
    }

    private static func frame(_ el: AXUIElement) -> CGRect {
        var pRef: CFTypeRef?, sRef: CFTypeRef?
        var p = CGPoint.zero, s = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pRef) == .success, let v = pRef {
            AXValueGetValue(v as! AXValue, .cgPoint, &p)
        }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sRef) == .success, let v = sRef {
            AXValueGetValue(v as! AXValue, .cgSize, &s)
        }
        return CGRect(origin: p, size: s)
    }
}
