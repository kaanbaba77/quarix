import AppKit
import UniformTypeIdentifiers
import Core

/// System Settings in search results: loaded once in the background (about 30 ms), opened by deep link.
enum SettingsIndex {
    private(set) static var items: [SettingsItem] = []
    private static var icons: [String: NSImage] = [:]
    static let appIcon = NSWorkspace.shared.icon(forFile: "/System/Applications/System Settings.app")

    static func load() {
        DispatchQueue.global(qos: .utility).async {
            let list = SettingsCatalog.load()
            DispatchQueue.main.async { items = list }
        }
    }

    static func icon(_ it: SettingsItem) -> NSImage {
        guard let t = it.iconType else { return appIcon }
        if let i = icons[t] { return i }
        let i = UTType(t).map { NSWorkspace.shared.icon(for: $0) } ?? appIcon
        icons[t] = i
        return i
    }

    static func result(_ it: SettingsItem) -> LResult {
        LResult(kind: .setting, title: it.title, subtitle: it.isPane ? "System Settings" : "System Settings  ›  \(it.pane)",
                badge: "Settings", run: { open(it) }, setting: it)
    }

    static func open(_ it: SettingsItem) {
        guard let u = URL(string: it.url) else { return }
        NSWorkspace.shared.open(u)
    }
}
