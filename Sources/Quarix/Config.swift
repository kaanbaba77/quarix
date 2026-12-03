import Foundation

struct Config: Codable {
    var launcherHotkey = "cmd+space"
    var explorerHotkey = "opt+cmd+e"
    var indexRoots = ["~"]
    var excludeNames = ["node_modules", "__pycache__", "DerivedData", "venv", "site-packages", "Pods",
                        "bower_components", ".build", "Caches"]
    var excludePaths = ["~/Library"]
    var showHiddenFiles = false
    var pinnedFolders: [String] = []
    var openFoldersInExplorer = true
    var terminalApp = "Terminal"
    var foldersFirst = true
    var launcherPreview = true
    var explorerPreview = true
    var explorerFolderSizes = true
    var explorerIconSize = 96
    var explorerAutoIcons = true          // icon view for folders that are mostly photos/videos
    var checkForUpdates = true            // release builds only: a daily look at GitHub Releases
    var clipboardHistory = true
    var clipboardHotkey = "ctrl+cmd+v"
    var windowsHotkey = ""                // optional, e.g. "ctrl+cmd+w"
    var processesHotkey = ""              // optional, e.g. "ctrl+cmd+p"
    var clipboardMaxItems = 500
    var clipboardIgnoreApps = ["com.agilebits.onepassword7", "com.1password.1password", "com.bitwarden.desktop",
                               "com.apple.keychainaccess", "com.apple.Passwords", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal"]

    static let dir: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = support.appendingPathComponent("Quarix")
        // the app used to be called Quarry, and before that MacSearch: bring its settings, index and clipboard history along
        for oldName in ["Quarry", "MacSearch"] {
            let old = support.appendingPathComponent(oldName)
            if !FileManager.default.fileExists(atPath: u.path), FileManager.default.fileExists(atPath: old.path) {
                try? FileManager.default.moveItem(at: old, to: u)
            }
        }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let url = dir.appendingPathComponent("config.json")

    static var shared: Config = load()

    static func load() -> Config {
        if let d = try? Data(contentsOf: url) {
            // tolerate partial files: decode onto defaults
            if let c = try? JSONDecoder().decode(Config.self, from: d) { return c }
            if var obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let defData = try? JSONEncoder().encode(Config()),
               let def = try? JSONSerialization.jsonObject(with: defData) as? [String: Any] {
                for (k, v) in def where obj[k] == nil { obj[k] = v }
                if let merged = try? JSONSerialization.data(withJSONObject: obj),
                   let c = try? JSONDecoder().decode(Config.self, from: merged) { return c }
            }
        }
        let c = Config()
        c.save()
        return c
    }

    func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let d = try? e.encode(self) { try? d.write(to: Config.url, options: .atomic) }
    }

    static func expand(_ p: String) -> String {
        var s = (p as NSString).expandingTildeInPath
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    var resolvedRoots: [String] {
        var r = indexRoots.map(Config.expand)
        let icloud = Config.expand("~/Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud) && !r.contains(icloud) { r.append(icloud) }
        return r
    }
}

/// Usage counts ("frecency") so the things you open often float to the top.
final class Usage {
    static let shared = Usage()
    private var counts: [String: Double] = [:]
    private var last: [String: Double] = [:]
    private let url = Config.dir.appendingPathComponent("usage.json")
    private var saveWork: DispatchWorkItem?

    init() {
        if let d = try? Data(contentsOf: url), let o = try? JSONDecoder().decode([String: [Double]].self, from: d) {
            for (k, v) in o where v.count == 2 { counts[k] = v[0]; last[k] = v[1] }
        }
    }

    func record(_ path: String) {
        counts[path, default: 0] += 1
        last[path] = Date().timeIntervalSince1970
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: w)
    }

    func boost(_ path: String) -> Int {
        guard let c = counts[path] else { return 0 }
        let age = (Date().timeIntervalSince1970 - (last[path] ?? 0)) / 86400
        let recency = age < 1 ? 1.0 : age < 7 ? 0.7 : age < 30 ? 0.4 : 0.2
        return Int(log2(1 + c) * 60 * recency)
    }

    func recent(_ n: Int) -> [String] {
        last.sorted { $0.value > $1.value }.prefix(n * 2).map { $0.key }
            .filter { FileManager.default.fileExists(atPath: $0) }.prefix(n).map { $0 }
    }

    private func save() {
        var o: [String: [Double]] = [:]
        for (k, v) in counts { o[k] = [v, last[k] ?? 0] }
        if let d = try? JSONEncoder().encode(o) { try? d.write(to: url, options: .atomic) }
    }
}
