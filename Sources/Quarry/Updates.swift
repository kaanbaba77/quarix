import AppKit
import Core

/// Tells you when a newer Quarry is published on GitHub Releases: once a day in the background, and from
/// ⚡︎ menu › Check for Updates. Only active in builds made with UPDATE_REPO (scripts/release.sh); it sends
/// nothing but a request for the latest release, and never installs anything by itself.
enum Updates {
    typealias Release = Versions.Release

    static var repo: String? {
        guard let r = Bundle.main.object(forInfoDictionaryKey: "MSUpdateRepo") as? String, r.contains("/") else { return nil }
        return r
    }
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    private(set) static var available: Release?
    private static let skipKey = "UpdatesSkipVersion"
    private static var timer: Timer?

    static func start() {
        guard repo != nil, timer == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { check(manual: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in check(manual: false) }
    }

    static func check(manual: Bool) {
        guard let repo, manual || Config.shared.checkForUpdates,
              let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=10") else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Quarry/\(current)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            let rel = ok ? data.flatMap(Versions.parseGitHubRelease) : nil
            DispatchQueue.main.async { finished(rel, manual: manual) }
        }.resume()
    }

    private static func finished(_ rel: Release?, manual: Bool) {
        guard let rel else {
            if manual { alert("Couldn't check for updates", "GitHub didn't answer. Check your internet connection and try again.") }
            return
        }
        guard Versions.isNewer(rel.version, than: current) else {
            available = nil
            if manual { alert("\(AppInfo.name) is up to date", "You have the latest version, \(current).") }
            return
        }
        available = rel
        if manual { offer(rel); return }
        if UserDefaults.standard.string(forKey: skipKey) != rel.version {
            Toast.show("\(AppInfo.name) \(rel.version) is available — ⚡︎ menu › Download Update", symbol: "arrow.down.circle")
        }
    }

    /// The "Quarry X is available" dialog (manual check, or the ⚡︎ menu item).
    static func offer(_ rel: Release) {
        let a = NSAlert()
        a.messageText = "\(AppInfo.name) \(rel.version) is available"
        a.informativeText = "You have \(current). Download it, open the disk image and drag \(AppInfo.name) to Applications to replace this version."
        a.addButton(withTitle: "Download")
        a.addButton(withTitle: "Later")
        a.addButton(withTitle: "Skip This Version")
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(rel.dmg ?? rel.page)
        case .alertThirdButtonReturn: UserDefaults.standard.set(rel.version, forKey: skipKey)
        default: break
        }
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
