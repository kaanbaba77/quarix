import AppKit
import Core

/// The Windows and Processes tabs of the launcher (Search · Windows · Processes · Clipboard).
extension LauncherController.Mode {
    var title: String { ["Search", "Windows", "Processes", "Clipboard"][rawValue] }
    var symbol: String { ["magnifyingglass", "macwindow.on.rectangle", "server.rack", "doc.on.clipboard"][rawValue] }
    var placeholder: String {
        ["Search apps, files, folders, or calculate…", "Switch to a window…", "Filter servers, apps and processes…", "Search clipboard history…"][rawValue]
    }
    var hints: String {
        switch self {
        case .search: return LauncherController.hints
        case .windows: return "↩ switch   ⌘M minimize   ⌘W close window   ⌘K more"
        case .processes: return "↩ open / switch   ⌘⌫ stop   ⌘C copy   ⌘K more"
        case .clipboard: return "↩ paste   ⌥↩ plain text   ⌘↩ copy   ⌘⌫ delete   ⌘K more"
        }
    }
    var tip: String {
        ["Apps, files, folders, commands", "Every open window, most recent first",
         "Local servers with their ports, apps and processes", "Everything you copied (\(AppDelegate.prettyHotkey(Config.shared.clipboardHotkey)))"][rawValue]
    }
}

extension LauncherController {

    // MARK: loading

    /// Called whenever the tab changes or the panel opens on a tab.
    func modeDidChange() {
        stopLiveRefresh()
        switch mode {
        case .windows: loadWindows()
        case .processes:
            loadProcesses()
            let t = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in self?.loadProcesses() }
            RunLoop.main.add(t, forMode: .common)
            liveTimer = t
        default: break
        }
    }

    func stopLiveRefresh() { liveTimer?.invalidate(); liveTimer = nil }

    private func loadWindows() {
        guard !winLoading else { return }
        winLoading = true
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let list = WindowList.list()
            DispatchQueue.main.async {
                guard let self else { return }
                self.winLoading = false
                let own = WindowList.ownWindows(AppDelegate.shared.explorers.compactMap(\.window))
                self.windowsCache = (list + own).sorted { $0.rank < $1.rank }
                if self.mode == .windows && self.panel.isVisible { self.reapply(firstLoad: true) }
            }
        }
    }

    private func loadProcesses() {
        guard !procLoading, panel.isVisible || procCache.isEmpty else { return }
        procLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snap = Processes.snapshot()
            DispatchQueue.main.async {
                guard let self else { return }
                let first = self.procCache.isEmpty
                self.procLoading = false
                self.procCache = snap
                if self.mode == .processes && self.panel.isVisible && !self.menuOpen { self.reapply(firstLoad: first) }
            }
        }
    }

    /// Rebuild the list for the current filter, keeping the selected item selected.
    private func reapply(firstLoad: Bool) {
        let key = selectedRow >= 0 && selectedRow < results.count ? identity(results[selectedRow]) : nil
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        let r = modeResults(q)
        var want = defaultRow(r, q)
        if !firstLoad, let key, let i = r.firstIndex(where: { identity($0) == key }) { want = i }
        apply(r, select: want)
    }

    private func identity(_ r: LResult) -> String {
        if let w = r.win { return "w\(w.pid)|\(w.title)|\(w.isAppEntry)" }
        if let a = r.app { return "a\(a.processIdentifier)" }
        if let p = r.proc { return "p\(p.pid)" }
        return r.title
    }

    func applyModeResults(_ q: String) {
        let r = modeResults(q)
        apply(r, select: defaultRow(r, q))
    }

    /// With no filter, the Windows tab starts on the *second* window, so ↩ flips back to the previous one (like ⌘Tab).
    private func defaultRow(_ r: [LResult], _ q: String) -> Int {
        mode == .windows && q.isEmpty && r.count > 1 && r[1].win != nil ? 1 : 0
    }

    private func modeResults(_ q: String) -> [LResult] {
        switch mode {
        case .windows: return windowResults(q)
        case .processes: return processResults(q)
        default: return []
        }
    }

    private func matches(_ q: String, _ hay: String) -> Bool {
        let words = q.split(separator: " ").map { Fold.foldString(String($0)) }
        guard !words.isEmpty else { return true }
        let h = Fold.foldString(hay)
        return words.allSatisfy { h.contains($0) }
    }

    private func info(_ s: String) -> LResult { LResult(kind: .command, title: s, subtitle: "", badge: "", stayOpen: true) }

    // MARK: Windows tab

    private func windowResults(_ q: String) -> [LResult] {
        if windowsCache.isEmpty { return [info(winLoading ? "Looking for windows…" : "No open windows")] }
        var out: [LResult] = []
        for w in windowsCache where matches(q, w.title + " " + w.appName) {
            var title = w.title.isEmpty ? w.appName : w.title
            var sub = w.appName
            if w.isAppEntry {
                title = w.appName
                sub = w.windowCount == 0 ? "No windows on this desktop" : "\(w.windowCount) window\(w.windowCount == 1 ? "" : "s")"
            }
            let state = w.minimized ? "Minimized" : w.appHidden ? "Hidden" : w.onOtherDesktop ? "Other desktop" : ""
            out.append(LResult(kind: .window, title: title, subtitle: sub, path: w.appPath, badge: state, win: w))
        }
        if out.isEmpty { out.append(info("No windows match “\(q)”")) }
        if !WindowList.canSeeWindows {
            out.append(LResult(kind: .command, title: "See each window, not just apps", subtitle: "Allow \(AppInfo.name) under Accessibility (opens Setup)",
                               badge: "", run: { AppDelegate.shared.showSetup(nil) }))
        }
        return out
    }

    // MARK: Processes tab

    private static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/", "/usr/bin/"]

    /// A dev server: listens on a normal port (not one of the random 49152+ ports apps use internally),
    /// and was started from one of your folders rather than being a system service.
    static func isServer(_ p: ProcInfo) -> Bool {
        p.ports.contains { $0 < 49152 } && !p.cwd.isEmpty && p.cwd != "/" && !systemPrefixes.contains { p.path.hasPrefix($0) }
    }

    private func processResults(_ q: String) -> [LResult] {
        if procCache.isEmpty { return [info("Reading processes…")] }
        let me = getpid()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
        let bundles: [(NSRunningApplication, String)] = apps.compactMap { a in a.bundleURL.map { (a, $0.path + "/") } }
        var appTotals: [pid_t: (cpu: Double, kb: Int64, n: Int)] = [:]
        var servers: [ProcInfo] = [], others: [ProcInfo] = []
        for p in procCache where p.pid != me {
            if Self.isServer(p) { servers.append(p); continue }
            if let (a, _) = bundles.first(where: { p.path.hasPrefix($0.1) }) {
                var t = appTotals[a.processIdentifier] ?? (0, 0, 0)
                t.cpu += p.cpu; t.kb += p.rssKB; t.n += 1
                appTotals[a.processIdentifier] = t
                continue
            }
            others.append(p)
        }
        func cpuBadge(_ c: Double) -> String { c >= 0.5 ? String(format: "%.0f%% CPU", c) : "" }

        var serverRows: [LResult] = []
        for p in servers.sorted(by: { $0.ports.first ?? 0 < $1.ports.first ?? 0 }) {
            let portList = p.ports.map(String.init)
            guard matches(q, "\(p.name) \(p.shortCommand) \(p.cwd) localhost " + portList.map { ":" + $0 + " " + $0 }.joined(separator: " ")) else { continue }
            let main = p.ports.first { $0 < 49152 } ?? p.ports[0]
            let title = "localhost:\(main)" + (p.ports.count > 1 ? "  +\(p.ports.count - 1)" : "")
            let sub = abbreviate(p.cwd) + "  ·  " + p.shortCommand + (p.exposed ? "  ·  open to your network" : "")
            serverRows.append(LResult(kind: .process, title: title, subtitle: sub, badge: cpuBadge(p.cpu), size: p.rssKB * 1024, proc: p))
        }

        var appRows: [LResult] = []
        for a in apps.sorted(by: { (appTotals[$0.processIdentifier]?.kb ?? 0) > (appTotals[$1.processIdentifier]?.kb ?? 0) }) {
            let name = a.localizedName ?? "App"
            guard matches(q, name + " " + (a.bundleIdentifier ?? "")) else { continue }
            let t = appTotals[a.processIdentifier] ?? (0, 0, 1)
            let sub = (a.isHidden ? "Hidden  ·  " : "") + (t.n > 1 ? "\(t.n) processes" : "App")
            appRows.append(LResult(kind: .process, title: name, subtitle: sub, path: a.bundleURL?.path, badge: cpuBadge(t.cpu),
                                   size: t.kb * 1024, app: a))
        }

        var procRows: [LResult] = []
        let sorted = others.sorted { ($0.cpu, $0.rssKB) > ($1.cpu, $1.rssKB) }
        for p in sorted {
            let ports = p.ports.map { ":\($0)" }.joined(separator: " ")
            guard matches(q, "\(p.name) \(p.shortCommand) \(p.pid) \(ports)") else { continue }
            let sub = (ports.isEmpty ? "" : "listening on \(ports)  ·  ") + p.shortCommand
            procRows.append(LResult(kind: .process, title: p.name, subtitle: sub, badge: cpuBadge(p.cpu), size: p.rssKB * 1024, proc: p))
            if q.isEmpty && procRows.count >= 40 { break }     // keep it tidy: the busiest 40 unless you search
        }

        var out: [LResult] = []
        func section(_ name: String, _ rows: [LResult], _ total: Int? = nil) {
            guard !rows.isEmpty else { return }
            let count = total.map { $0 > rows.count ? "\(rows.count) of \($0)" : "\(rows.count)" } ?? "\(rows.count)"
            out.append(LResult(kind: .header, title: name, subtitle: count, badge: ""))
            out += rows
        }
        section("Servers", serverRows)
        section("Apps", appRows)
        section(q.isEmpty ? "Busiest processes" : "Processes", procRows, q.isEmpty ? others.count : nil)
        if out.isEmpty { return [info(q.isEmpty ? "Nothing running" : "Nothing matches “\(q)”")] }
        if serverRows.isEmpty && q.isEmpty {
            out.insert(contentsOf: [LResult(kind: .header, title: "Servers", subtitle: "none running", badge: "")], at: 0)
        }
        return out
    }

    // MARK: rows

    func headerCell(_ tv: NSTableView, _ r: LResult) -> NSView {
        let id = NSUserInterfaceItemIdentifier("hdr")
        let v = (tv.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? {
            let c = NSTableCellView(); c.identifier = id
            let t = NSTextField(labelWithString: ""), n = NSTextField(labelWithString: "")
            t.font = .systemFont(ofSize: 11, weight: .semibold); t.textColor = .secondaryLabelColor
            n.font = .systemFont(ofSize: 11); n.textColor = .tertiaryLabelColor
            for x in [t, n] { x.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(x) }
            c.textField = t
            n.identifier = .init("count")
            NSLayoutConstraint.activate([
                t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 22), t.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -3),
                n.leadingAnchor.constraint(equalTo: t.trailingAnchor, constant: 6), n.firstBaselineAnchor.constraint(equalTo: t.firstBaselineAnchor),
            ])
            return c
        }()
        v.textField?.stringValue = r.title.uppercased()
        (v.subviews.first { $0.identifier?.rawValue == "count" } as? NSTextField)?.stringValue = r.subtitle
        return v
    }

    func modeIcon(_ r: LResult) -> (NSImage, NSColor?) {
        if let p = r.path, r.win != nil || r.app != nil { return (Icons.cachedExact(p) ?? Icons.exact(p), nil) }
        if r.win != nil { return (Icons.app, nil) }
        if let p = r.proc {
            return Self.isServer(p) ? (Icons.symbol("network", size: 20), .systemGreen) : (Icons.symbol("gearshape", size: 18), .secondaryLabelColor)
        }
        return (Icons.symbol("app", size: 18), .secondaryLabelColor)
    }

    // MARK: actions

    /// ↩ on a window / server / app / process. Returns true if handled.
    func activateModeRow(_ r: LResult, row: Int, mods: NSEvent.ModifierFlags) -> Bool {
        if let w = r.win { hide(); WindowList.focus(w); return true }
        if let a = r.app { hide(); if a.isHidden { a.unhide() }; a.activate(); return true }
        if let p = r.proc {
            if Self.isServer(p), let port = p.ports.first(where: { $0 < 49152 }) { hide(); openLocal(port); return true }
            showModeMenu(row)        // plain processes: ↩ shows what you can do with it
            return true
        }
        return false
    }

    private func openLocal(_ port: UInt16) {
        if let u = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(u) }
    }

    func handleModeKey(_ e: NSEvent, mods: NSEvent.ModifierFlags, sel: Int) -> Bool {
        guard mode == .windows || mode == .processes, mods.contains(.command), sel >= 0, sel < results.count else { return false }
        let r = results[sel]
        let c = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if mode == .windows, let w = r.win, !w.isAppEntry {
            if c == "m" { WindowList.minimize(w); refreshSoon(); return true }
            if c == "w" { WindowList.close(w); refreshSoon(); return true }
        }
        if mode == .processes {
            if e.keyCode == 51 { stop(r, force: false); return true }       // ⌘⌫
            if c == "c" && (field.currentEditor()?.selectedRange.length ?? 0) == 0 {
                if let p = r.proc, Self.isServer(p), let port = p.ports.first(where: { $0 < 49152 }) { copy("http://localhost:\(port)") }
                else if let p = r.proc { copy(p.args) }
                else if let a = r.app { copy(a.localizedName ?? "") }
                return true
            }
        }
        return false
    }

    private func copy(_ s: String) { FileOps.copyText(s); flashFooter("Copied \(s.count > 60 ? String(s.prefix(60)) + "…" : s)") }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.mode == .windows ? self.loadWindows() : self.loadProcesses()
        }
    }

    private func stop(_ r: LResult, force: Bool) {
        if force {
            let a = NSAlert()
            a.messageText = "Force stop \(r.app?.localizedName ?? r.proc?.name ?? "this process")?"
            a.informativeText = "It ends immediately; unsaved work in it is lost."
            a.addButton(withTitle: "Force Stop"); a.addButton(withTitle: "Cancel")
            a.buttons[0].hasDestructiveAction = true
            menuOpen = true
            let ok = a.runModal() == .alertFirstButtonReturn
            menuOpen = false
            if panel.isVisible { panel.makeKey(); panel.makeFirstResponder(field) }
            guard ok else { return }
        }
        if let a = r.app {
            _ = force ? a.forceTerminate() : a.terminate()
            flashFooter("\(force ? "Force stopped" : "Asked to quit"): \(a.localizedName ?? "app")")
        } else if let p = r.proc {
            if kill(p.pid, force ? SIGKILL : SIGTERM) == 0 {
                flashFooter("Stopped \(p.name) (pid \(p.pid))")
            } else {
                NSSound.beep(); flashFooter("Couldn't stop \(p.name): \(String(cString: strerror(errno)))")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.loadProcesses() }
    }

    private func showModeMenu(_ row: Int) {
        guard let m = modeMenu(for: row) else { return }
        select(row: row)
        menuOpen = true
        let rect = table.rect(ofRow: row)
        m.popUp(positioning: nil, at: NSPoint(x: rect.maxX - 260, y: rect.maxY - 4), in: table)
        menuOpen = false
        if panel.isVisible { panel.makeKey(); panel.makeFirstResponder(field) }
    }

    /// ⌘K / right-click menu for windows, servers, apps and processes.
    func modeMenu(for row: Int) -> NSMenu? {
        guard row >= 0, row < results.count else { return nil }
        let r = results[row]
        let m = NSMenu()
        func add(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], symbol: String, _ f: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, key: key, mods: mods, action: f)
            i.image = Icons.symbol(symbol, size: 13)
            m.addItem(i)
        }
        if let w = r.win {
            add("Switch to Window", "\r", [], symbol: "macwindow") { [weak self] in self?.hide(); WindowList.focus(w) }
            if !w.isAppEntry {
                add("Minimize", "m", symbol: "minus.square") { [weak self] in WindowList.minimize(w); self?.refreshSoon() }
                add("Close Window", "w", symbol: "xmark.square") { [weak self] in WindowList.close(w); self?.refreshSoon() }
            }
            if let app = NSRunningApplication(processIdentifier: w.pid), w.pid != getpid() {
                m.addItem(.separator())
                add("Hide \(w.appName)", symbol: "eye.slash") { [weak self] in app.hide(); self?.refreshSoon() }
                add("Quit \(w.appName)", symbol: "xmark.circle") { [weak self] in app.terminate(); self?.refreshSoon() }
            }
            return m
        }
        if let a = r.app {
            let name = a.localizedName ?? "App"
            add("Switch to \(name)", "\r", [], symbol: "arrow.up.forward.app") { [weak self] in self?.hide(); a.unhide(); a.activate() }
            add(a.isHidden ? "Show" : "Hide", symbol: "eye.slash") { [weak self] in _ = a.isHidden ? a.unhide() : a.hide(); self?.refreshSoon() }
            if let p = a.bundleURL?.path {
                add("Show in Explorer", symbol: "folder") { [weak self] in self?.hide(); AppDelegate.shared.reveal(p) }
            }
            m.addItem(.separator())
            add("Quit \(name)", "\u{8}", [.command], symbol: "xmark.circle") { [weak self] in self?.stop(r, force: false) }
            add("Force Quit…", symbol: "exclamationmark.octagon") { [weak self] in self?.stop(r, force: true) }
            return m
        }
        guard let p = r.proc else { return nil }
        for port in p.ports.prefix(6) {
            add("Open localhost:\(port) in Browser", port == p.ports.first && Self.isServer(p) ? "\r" : "", [], symbol: "safari") { [weak self] in
                self?.hide(); self?.openLocal(port)
            }
        }
        if let port = p.ports.first { add("Copy URL", "c", symbol: "link") { [weak self] in self?.copy("http://localhost:\(port)") } }
        if !p.cwd.isEmpty && p.cwd != "/" {
            add("Show Folder in Explorer", symbol: "folder") { [weak self] in self?.hide(); AppDelegate.shared.openFolder(p.cwd) }
            add("Open Terminal Here", symbol: "terminal") { [weak self] in self?.hide(); FileOps.openInTerminal(p.cwd) }
        }
        add("Copy Command", p.ports.isEmpty ? "c" : "", symbol: "terminal") { [weak self] in self?.copy(p.args) }
        add("Copy PID (\(p.pid))", symbol: "number") { [weak self] in self?.copy(String(p.pid)) }
        m.addItem(.separator())
        add("Stop", "\u{8}", [.command], symbol: "stop.circle") { [weak self] in self?.stop(r, force: false) }
        add("Force Stop…", symbol: "exclamationmark.octagon") { [weak self] in self?.stop(r, force: true) }
        return m
    }
}
