import AppKit
import ServiceManagement
import Core

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate!
    private(set) var index: FileIndex!
    private var launcher: LauncherController!
    private(set) var explorers: [ExplorerWindowController] = []
    private weak var lastExplorer: ExplorerWindowController?
    private var statusItem: NSStatusItem!
    private var statusInfo = NSMenuItem(title: "Indexing…", action: nil, keyEquivalent: "")
    private var loginItem = NSMenuItem()
    private var clipItem = NSMenuItem()
    private var updateItem = NSMenuItem()
    private var configWatcher: DispatchSourceFileSystemObject?
    private var configStamp = Date.distantPast
    private var usingFallbackHotkey = false
    private var pendingURLs: [URL] = []
    private var ready = false

    func applicationDidFinishLaunching(_ n: Notification) {
        AppDelegate.shared = self
        migrateDefaultsFromOldName()
        // keep the reason of a crash (macOS crash reports leave it out) in ~/Library/Application Support/Quarix/last-crash.txt
        NSSetUncaughtExceptionHandler { e in
            let text = "\(Date())\n\(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.prefix(20).joined(separator: "\n")
            try? text.write(to: Config.dir.appendingPathComponent("last-crash.txt"), atomically: true, encoding: .utf8)
        }
        // single instance
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0 != .current }?.activate()
            quitCompletely(nil); return
        }
        NSApp.setActivationPolicy(.accessory)
        retireOldVersions()
        buildMainMenu()
        buildStatusItem()
        makeIndex()
        AppCatalog.shared.load()
        SettingsIndex.load()
        Updates.start()
        launcher = LauncherController()
        ClipboardHistory.shared.start()
        registerHotkeys()
        watchConfig()
        if CommandLine.arguments.contains("--explorer") { newExplorer(nil) }
        if CommandLine.arguments.contains("--search") { DispatchQueue.main.async { self.launcher.show() } }
        ready = true
        application(NSApp, open: pendingURLs); pendingURLs = []
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.index?.retryProtected()
            self?.refreshHotkeysIfNeeded()
        }
        firstRunHelp()
    }

    func applicationWillTerminate(_ n: Notification) { index?.saveNow() }

    /// Bundle identifiers the app had before: Quarry, and before that MacSearch.
    static let oldBundleIDs = ["io.github.kaanbaba77.quarry", "app.macsearch.MacSearch"]

    /// Window sizes, column layouts, per-folder views… from when the app had an older name (one time).
    private func migrateDefaultsFromOldName() {
        let d = UserDefaults.standard, flag = "migratedFromOldNames"
        guard !d.bool(forKey: flag) else { return }
        for id in Self.oldBundleIDs {
            for (k, v) in d.persistentDomain(forName: id) ?? [:] where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: flag)
    }

    /// An older copy (Quarry / MacSearch) would fight over ⌘Space: stop it, and offer once to move it to the Trash.
    private func retireOldVersions() {
        for id in Self.oldBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) { app.forceTerminate() }
        }
        let key = "offeredOldAppRemoval"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let olds = Self.oldBundleIDs.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .filter { $0.path != Bundle.main.bundlePath && FileManager.default.fileExists(atPath: $0.path) }
        guard !olds.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let a = NSAlert()
            a.messageText = "Quarry is now called \(AppInfo.name)"
            a.informativeText = "Your settings, index and clipboard history came along. The old app isn't needed any more:\n\n"
                + olds.map(\.path).joined(separator: "\n")
            a.addButton(withTitle: "Move Old App to Trash")
            a.addButton(withTitle: "Keep It")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn {
                for u in olds { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
            }
        }
    }

    // MARK: - Quitting

    private var reallyQuit = false

    /// The only way to stop Quarix itself (⚡︎ menu › Quit, ⌥⌘Q, the "Quit Quarix" command).
    @objc func quitCompletely(_ s: Any?) {
        reallyQuit = true
        NSApp.terminate(nil)
    }

    /// Quit from the Dock or ⌘Q only closes the Explorer windows: the ⌘Space search keeps running in the menu bar.
    /// Logging out, restarting and shutting down still quit normally.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if reallyQuit { return .terminateNow }
        if let ev = NSAppleEventManager.shared().currentAppleEvent, ev.eventID == AEEventID(kAEQuitApplication),
           ev.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil {
            return .terminateNow      // logout / restart / shutdown
        }
        closeAllExplorers(nil)
        let hk = Self.prettyHotkey(Config.shared.launcherHotkey)
        Toast.show("Explorer closed — search (\(hk)) keeps running. Quit fully from the ⚡︎ menu.", symbol: "bolt.horizontal.circle")
        return .terminateCancel
    }

    @objc func closeAllExplorers(_ s: Any?) {
        for e in explorers { e.window?.close() }
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newExplorer(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard ready else { pendingURLs += urls; return }   // URLs can arrive before launch finishes
        for u in urls {
            if ["quarix", "quarry", "macsearch"].contains(u.scheme ?? "") {   // older names keep working
                // quarix://search?q=…   quarix://open?path=…   quarix://find?path=…&q=…
                let items = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let q = items.first { $0.name == "q" }?.value ?? ""
                let path = items.first { $0.name == "path" }?.value.map(Config.expand) ?? NSHomeDirectory()
                switch u.host {
                case "search": DispatchQueue.main.async { self.launcher.show(query: q) }
                case "clipboard": DispatchQueue.main.async { self.launcher.toggleClipboard() }
                case "windows": DispatchQueue.main.async { self.launcher.show(query: q, mode: .windows) }
                case "processes": DispatchQueue.main.async { self.launcher.show(query: q, mode: .processes) }
                case "open": openFolder(path)
                case "reveal": reveal(path)
                case "find":
                    let c = makeExplorer(path: path); c.showWindow(nil); c.search(q)
                default: break
                }
            } else if u.isFileURL { openFolder(u.path) }
        }
    }

    // MARK: - Index

    private func makeIndex() {
        let c = Config.shared
        let h = NSHomeDirectory()
        var protected: Set<String> = [h + "/Desktop", h + "/Documents", h + "/Downloads",
                                      h + "/Library/Mobile Documents/com~apple~CloudDocs"]
        for r in c.resolvedRoots where r.hasPrefix("/Volumes/") { protected.insert(r) }
        let rules = ScanRules(excludeNames: Set(c.excludeNames), excludePaths: Set(c.excludePaths.map(Config.expand)),
                              protectedPaths: protected)
        index?.stop()
        index = FileIndex(roots: c.resolvedRoots, rules: rules, cacheURL: Config.dir.appendingPathComponent("index.bin"))
        index.start()
    }

    @objc func reindex(_ s: Any?) { index.rescan() }

    // MARK: - Hotkeys

    private func registerHotkeys() {
        HotKeys.shared.unregisterAll()
        let c = Config.shared
        HotKeys.shared.register(c.launcherHotkey) { [weak self] in self?.launcher.toggle() }
        HotKeys.shared.register(c.explorerHotkey) { [weak self] in self?.explorerHotkey() }
        if !c.windowsHotkey.isEmpty { HotKeys.shared.register(c.windowsHotkey) { [weak self] in self?.launcher.toggleMode(.windows) } }
        if !c.processesHotkey.isEmpty { HotKeys.shared.register(c.processesHotkey) { [weak self] in self?.launcher.toggleMode(.processes) } }
        if c.clipboardHistory && !c.clipboardHotkey.isEmpty {
            HotKeys.shared.register(c.clipboardHotkey) { [weak self] in self?.launcher.toggleClipboard() }
        }
        usingFallbackHotkey = false
        if c.launcherHotkey.lowercased().replacingOccurrences(of: " ", with: "") == "cmd+space" && spotlightShortcutEnabled() {
            // Spotlight still owns ⌘Space: also listen on ⌥Space until the user turns Spotlight's shortcut off.
            HotKeys.shared.register("opt+space") { [weak self] in self?.launcher.toggle() }
            usingFallbackHotkey = true
        }
    }

    /// Drops the ⌥Space fallback once Spotlight releases ⌘Space.
    func refreshHotkeysIfNeeded() {
        if usingFallbackHotkey && !spotlightShortcutEnabled() { registerHotkeys() }
    }

    func spotlightShortcutEnabled() -> Bool {
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        guard let d = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
              let s = d["64"] as? [String: Any] else { return true }   // unknown -> assume default (enabled)
        return (s["enabled"] as? Bool) ?? ((s["enabled"] as? Int) == 1)
    }

    private func explorerHotkey() {
        if let e = lastExplorer ?? explorers.last, let w = e.window {
            if NSApp.isActive && w.isKeyWindow { newExplorer(nil); return }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else { newExplorer(nil) }
    }

    // MARK: - Explorer windows

    @discardableResult
    func makeExplorer(path: String) -> ExplorerWindowController {
        let c = ExplorerWindowController(path: path)
        explorers.append(c)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        return c
    }

    @objc func newExplorer(_ s: Any?) {
        let start = (lastExplorer?.currentPath) ?? NSHomeDirectory()
        let c = makeExplorer(path: s == nil ? start : NSHomeDirectory())
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    func openFolder(_ path: String) {
        if let e = lastExplorer ?? explorers.last, e.window?.isVisible == true {
            e.openInNewTab(path)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            let c = makeExplorer(path: path)
            c.showWindow(nil)
        }
    }

    func reveal(_ path: String) {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        if let e = lastExplorer ?? explorers.last, let w = e.window, w.isVisible {
            e.navigate(to: parent, select: name)
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            let c = makeExplorer(path: parent)
            c.showWindow(nil)
            c.navigate(to: parent, record: false, select: name)
        }
    }

    func explorerDidNavigate(_ e: ExplorerWindowController) { lastExplorer = e }

    func explorerClosed(_ e: ExplorerWindowController) {
        explorers.removeAll { $0 === e }
        if lastExplorer === e { lastExplorer = explorers.last }
        if explorers.isEmpty {
            DispatchQueue.main.async {
                if self.explorers.isEmpty { NSApp.setActivationPolicy(.accessory); Thumbs.clear(); Memory.release() }
            }
        }
    }

    // MARK: - Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Icons.symbol("bolt.horizontal.circle", size: 15, weight: .medium)
        statusItem.button?.image?.isTemplate = true
        let m = NSMenu()
        m.delegate = self
        let search = NSMenuItem(title: "Search…", action: #selector(showLauncher), keyEquivalent: "")
        search.target = self
        m.addItem(search)
        let ex = NSMenuItem(title: "New Explorer Window", action: #selector(newExplorer(_:)), keyEquivalent: "")
        ex.target = self
        m.addItem(ex)
        clipItem = NSMenuItem(title: "Clipboard History…", action: #selector(showClipboard), keyEquivalent: "")
        clipItem.target = self
        m.addItem(clipItem)
        m.addItem(.separator())
        statusInfo.isEnabled = false
        m.addItem(statusInfo)
        let re = NSMenuItem(title: "Reindex Now", action: #selector(reindex(_:)), keyEquivalent: "")
        re.target = self
        m.addItem(re)
        m.addItem(.separator())
        loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        m.addItem(loginItem)
        let set = NSMenuItem(title: "Edit Settings (config.json)…", action: #selector(openSettings(_:)), keyEquivalent: "")
        set.target = self
        m.addItem(set)
        let setup = NSMenuItem(title: "Setup…", action: #selector(showSetup(_:)), keyEquivalent: "")
        setup.target = self
        m.addItem(setup)
        updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")
        updateItem.target = self
        m.addItem(updateItem)
        if AppInfo.supportURL != nil {
            let sup = NSMenuItem(title: "Support \(AppInfo.name)…", action: #selector(openSupport), keyEquivalent: "")
            sup.target = self
            sup.image = Icons.symbol("heart", size: 13)
            m.addItem(sup)
        }
        let help = NSMenuItem(title: "Keyboard Shortcuts…", action: #selector(showHelp), keyEquivalent: "")
        help.target = self
        m.addItem(help)
        m.addItem(.separator())
        let quit = NSMenuItem(title: "Quit \(AppInfo.name)", action: #selector(quitCompletely(_:)), keyEquivalent: "q")
        quit.target = self
        m.addItem(quit)
        statusItem.menu = m
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        let d = index.data
        statusInfo.title = index.isScanning && d.liveCount == 0 ? "Indexing…"
            : "\(d.liveCount.formatted()) files indexed" + (index.lastScanDuration > 0 ? String(format: " · full scan %.2fs", index.lastScanDuration) : "")
        let waiting = index.waitingForPermission
        if !waiting.isEmpty && !SetupWindow.hasFullDiskAccess {
            statusInfo.title += "  ·  ⚠︎ waiting for access to " + waiting.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let hk = Config.shared.launcherHotkey.uppercased().replacingOccurrences(of: "CMD", with: "⌘").replacingOccurrences(of: "OPT", with: "⌥")
            .replacingOccurrences(of: "SHIFT", with: "⇧").replacingOccurrences(of: "CTRL", with: "⌃").replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: "SPACE", with: "Space")
        menu.items.first?.title = "Search…   \(hk)" + (usingFallbackHotkey ? " / ⌥Space" : "")
        clipItem.title = "Clipboard History…   " + Self.prettyHotkey(Config.shared.clipboardHotkey)
        clipItem.isHidden = !Config.shared.clipboardHistory
        updateItem.isHidden = Updates.repo == nil
        updateItem.title = Updates.available.map { "Download Update (\($0.version))…" } ?? "Check for Updates…"
        updateItem.image = Updates.available == nil ? nil : Icons.symbol("arrow.down.circle.fill", size: 13)
    }

    @objc private func showLauncher() { launcher.show() }
    @objc private func showClipboard() { launcher.toggleClipboard() }
    @objc func openSupport() { if let u = AppInfo.supportURL { NSWorkspace.shared.open(u) } }
    @objc private func checkUpdates() { if let r = Updates.available { Updates.offer(r) } else { Updates.check(manual: true) } }

    /// "ctrl+cmd+v" → "⌃⌘V"
    static func prettyHotkey(_ s: String) -> String {
        let parts = Set(s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) })
        let mods: [(Set<String>, String)] = [(["ctrl", "control", "⌃"], "⌃"), (["opt", "option", "alt", "⌥"], "⌥"),
                                             (["shift", "⇧"], "⇧"), (["cmd", "command", "⌘"], "⌘")]
        var out = mods.filter { !$0.0.isDisjoint(with: parts) }.map(\.1).joined()
        let all = mods.reduce(Set<String>()) { $0.union($1.0) }
        if let key = parts.first(where: { !all.contains($0) }) { out += key == "space" ? "Space" : key.uppercased() }
        return out
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change login item"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }

    @objc func openSettings(_ s: Any?) {
        Config.shared.save()
        NSWorkspace.shared.open([Config.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private func watchConfig() {
        configStamp = (try? Config.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let fd = open(Config.dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        s.setEventHandler { [weak self] in self?.configMaybeChanged() }
        s.setCancelHandler { close(fd) }
        s.resume()
        configWatcher = s
        // the file itself may be rewritten in place
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.configMaybeChanged() }
    }

    private func configMaybeChanged() {
        let stamp = (try? Config.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard stamp > configStamp else { return }
        configStamp = stamp
        let old = Config.shared
        Config.shared = Config.load()
        let c = Config.shared
        registerHotkeys()
        if old.indexRoots != c.indexRoots || old.excludeNames != c.excludeNames || old.excludePaths != c.excludePaths {
            makeIndex()
        }
        explorers.forEach { $0.reloadSidebar() }
    }

    // MARK: - Help / first run

    @objc func showHelp() {
        let a = NSAlert()
        a.messageText = "\(AppInfo.name) shortcuts"
        a.informativeText = """
        SEARCH (\(Config.shared.launcherHotkey))
        ↩ open · ⌘↩ show in Explorer · ⌥↩ show in Finder
        ⌘C copy path · ⌥⌘C copy name · ⌘T open Terminal here
        ⇥ browse into folder · type ~/ or / to browse paths
        ⌘1–9 open result · ⌘K actions (Open With, Trash, Copy…) · math like 12*(3+4)
        Filters: ext:pdf  kind:image|video|doc|code|folder  in:~/Desktop
                 modified:today|week|<3d  size:>100mb  (combine freely)
        Typos are forgiven (≈) · "phrase searches inside files (line + preview)

        TABS: Search · Windows · Processes · Clipboard — ⌃⇥ switches, ⌫ on an empty box returns to Search
        Windows: ↩ switch · ⌘M minimize · ⌘W close  ·  Processes: ↩ open server / switch app · ⌘⌫ stop · ⌘C copy URL

        CLIPBOARD HISTORY (\(Self.prettyHotkey(Config.shared.clipboardHotkey)))
        ↩ paste into the app you were using · ⌥↩ plain text · ⌘↩ copy only
        ⇧⌘P pin · ⌘⌫ delete · ⌫ on an empty box goes back to search

        EXPLORER (\(Config.shared.explorerHotkey))
        ↩ open · F2 rename · ⌫ up a folder · ⌘⌫ / Delete → Trash
        ⇧Delete delete permanently · Space Quick Look
        ⌘X cut · ⌘C copy · ⌘V paste · ⌥⌘V move here · ⌘D duplicate
        ⌘1 list · ⌘2 icons with thumbnails (⌘+ ⌘− or pinch to resize)
        F2 with several items selected: batch rename (replace, regex, ###…)
        ⌥⌘C copy path · ⌘L edit path (Tab completes) · click the path bar to jump
        ⌘F filter, ↩ = search subfolders (filters like ext:pdf work here too)
        ⌘T new tab · ⌘N new window · ⇧⌘N new folder · ⌥⌘N new text file
        ⌘[ ⌘] or ⌥← ⌥→ back/forward · ⌘↑ parent · ⇧⌘. hidden files · ⌘I properties
        Right-click anything for Copy Path, Open With, Terminal, editor, Zip…

        Settings live in \(Config.url.path) and reload automatically.
        """
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func firstRunHelp() {
        let key = "didShowSetup5"   // new name = new identity: permissions need granting again, so show Setup once
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { SetupWindow.show() }
    }

    @objc func showSetup(_ s: Any?) { SetupWindow.show() }

    // MARK: - Main menu (active when an Explorer window is in front)

    private func buildMainMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            mi.submenu = m
            main.addItem(mi)
            return m
        }
        func i(_ t: String, _ a: String, _ k: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let m = NSMenuItem(title: t, action: NSSelectorFromString(a), keyEquivalent: k)
            m.keyEquivalentModifierMask = mods
            return m
        }
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        let f2 = String(Character(UnicodeScalar(NSF2FunctionKey)!))
        let appMenu = [
            NSMenuItem(title: "About \(AppInfo.name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            { let m = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ","); m.target = self; return m }(),
            { let m = NSMenuItem(title: "Keyboard Shortcuts", action: #selector(showHelp), keyEquivalent: "/"); m.target = self; return m }(),
            .separator(),
            NSMenuItem(title: "Hide \(AppInfo.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            { let m = NSMenuItem(title: "Close Explorer Windows", action: #selector(closeAllExplorers(_:)), keyEquivalent: "q"); m.target = self; return m }(),
            { let m = NSMenuItem(title: "Quit \(AppInfo.name) Completely", action: #selector(quitCompletely(_:)), keyEquivalent: "q")
              m.keyEquivalentModifierMask = [.command, .option]; m.target = self; return m }(),
        ]
        _ = sub("\(AppInfo.name)", appMenu)
        _ = sub("File", [
            { let m = NSMenuItem(title: "New Window", action: #selector(newExplorer(_:)), keyEquivalent: "n"); m.target = self; return m }(),
            i("New Tab", "newTab:", "t"),
            i("New Folder", "newFolder:", "n", [.command, .shift]),
            i("New Text Document", "newTextFile:", "n", [.command, .option]),
            .separator(),
            i("Open", "openSelectionAction:", down),
            i("Open in Terminal", "openInTerminal:", "t", [.command, .option]),
            i("Show in Finder", "revealInFinder:", "r", [.command, .shift]),
            .separator(),
            i("Properties", "getInfo:", "i"),
            i("Compress to ZIP", "compress:"),
            .separator(),
            i("Close", "performClose:", "w"),
        ])
        _ = sub("Edit", [
            i("Undo", "undo:", "z"), i("Redo", "redo:", "z", [.command, .shift]), .separator(),
            i("Cut", "cut:", "x"), i("Copy", "copy:", "c"), i("Paste", "paste:", "v"),
            i("Move Here (Paste)", "pasteMove:", "v", [.command, .option]),
            i("Select All", "selectAll:", "a"), .separator(),
            i("Copy Path", "copyPath:", "c", [.command, .option]),
            i("Duplicate", "duplicate:", "d"),
            i("Rename", "renameSelection:", f2, []),
            i("Move to Trash", "trashSelection:", "\u{8}"),
            i("Delete Permanently…", "deletePermanently:", "\u{8}", [.command, .option]),
            .separator(),
            i("Filter / Search", "focusSearch:", "f"),
        ])
        _ = sub("View", [
            i("as List", "viewAsList:", "1"),
            i("as Icons", "viewAsIcons:", "2"),
            i("Bigger Icons", "biggerIcons:", "="),
            i("Smaller Icons", "smallerIcons:", "-"),
            .separator(),
            i("Show Hidden Files", "toggleHidden:", ".", [.command, .shift]),
            i("Folders First", "toggleFoldersFirst:"),
            i("Quick Look", "toggleQuickLook:", "y"),
            i("Show Preview Pane", "togglePreviewPane:", "p", [.command, .shift]),
            i("Show Folder Sizes", "toggleFolderSizes:"),
            i("Refresh", "refresh:", "r"),
            .separator(),
            i("Show Tab Bar", "toggleTabBar:"),
            i("Show All Tabs", "toggleTabOverview:", "\\", [.command, .shift]),
            i("Enter Full Screen", "toggleFullScreen:", "f", [.command, .control]),
        ])
        _ = sub("Go", [
            i("Back", "goBack:", "["), i("Forward", "goForward:", "]"),
            i("Enclosing Folder", "goUp:", up),
            .separator(),
            i("Home", "goHome:", "h", [.command, .shift]),
            i("Desktop", "goDesktop:", "d", [.command, .shift]),
            i("Documents", "goDocuments:", "o", [.command, .shift]),
            i("Downloads", "goDownloads:", "l", [.command, .option]),
            i("Applications", "goApplications:", "a", [.command, .shift]),
            i("Macintosh HD", "goRoot:", "c", [.command, .shift]),
            .separator(),
            i("Go to Path…", "focusPath:", "l"),
            i("Go to Folder…", "focusPath:", "g", [.command, .shift]),
        ])
        let win = sub("Window", [
            i("Minimize", "performMiniaturize:", "m"),
            i("Zoom", "performZoom:"),
            .separator(),
            i("Show Previous Tab", "selectPreviousTab:", "\t", [.control, .shift]),
            i("Show Next Tab", "selectNextTab:", "\t", [.control]),
            i("Merge All Windows", "mergeAllWindows:"),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }
}
