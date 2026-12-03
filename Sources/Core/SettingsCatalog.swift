import Foundation

/// Searchable System Settings: every pane plus the topics inside it ("Night Shift", "Text Replacements",
/// "Full Disk Access"…), read from System Settings' own search index, so it always matches this macOS version.
public struct SettingsItem {
    public let title: String          // "Night Shift" or, for a pane, "Displays"
    public let pane: String           // "Displays"
    public let url: String            // x-apple.systempreferences:<pane id>?<anchor>
    public let iconType: String?      // UTType of the pane's icon
    public let isPane: Bool
    let titleFold: [UInt8]
    let keywordFold: [UInt8]          // " word word … " for word-start matching
}

public enum SettingsCatalog {
    public static let extensionsDir = "/System/Library/ExtensionKit/Extensions"

    /// Extra words for panes whose index is empty or misses everyday names.
    static let extraKeywords: [String: String] = [
        "com.apple.wifi-settings-extension": "wifi wi-fi wireless network internet hotspot ssid router",
        "com.apple.systempreferences.GeneralSettings": "general",
        "com.apple.Trackpad-Settings.extension": "trackpad tap to click scroll gestures swipe natural scrolling force click tracking speed",
        "com.apple.Mouse-Settings.extension": "mouse scroll natural scrolling tracking speed double click right click",
        "com.apple.Notifications-Settings.extension": "notifications alerts banners badges previews",
        "com.apple.Desktop-Settings.extension": "dock desktop stage manager hot corners mission control windows minimize magnification widgets default browser",
        "com.apple.ControlCenter-Settings.extension": "control center menu bar menubar battery percentage clock now playing",
        "com.apple.Focus-Settings.extension": "focus do not disturb dnd sleep work",
        "com.apple.Wallpaper-Settings.extension": "wallpaper background desktop picture",
        "com.apple.settings.Storage": "storage disk space free up clean manage",
        "com.apple.Software-Update-Settings.extension": "software update upgrade macos version automatic updates",
        "com.apple.Localization-Settings.extension": "language region locale date format calendar temperature first day week number format",
        "com.apple.Time-Machine-Settings.extension": "time machine backup restore",
        "com.apple.Touch-ID-Settings.extension": "touch id fingerprint password apple watch unlock",
        "com.apple.Internet-Accounts-Settings.extension": "internet accounts mail google exchange calendar contacts",
        "com.apple.Battery-Settings.extension": "battery power energy saver low power mode charging health adapter sleep",
        "com.apple.Startup-Disk-Settings.extension": "startup disk boot",
        "com.apple.Profiles-Settings.extension": "profiles mdm device management configuration",
        "com.apple.LoginItems-Settings.extension": "login items startup open at login background apps extensions",
        "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension": "vpn",
        "com.apple.Game-Center-Settings.extension": "game center",
        "com.apple.Game-Controller-Settings.extension": "game controllers controller gamepad joystick",
        "com.apple.Family-Settings.extension": "family sharing children parental",
        "com.apple.Displays-Settings.extension": "display displays monitor screen resolution brightness night shift true tone refresh rate external",
        "com.apple.Sound-Settings.extension": "sound volume output input speakers microphone alert",
        "com.apple.Keyboard-Settings.extension": "keyboard shortcuts key repeat input sources text replacements dictation function keys",
        "com.apple.Appearance-Settings.extension": "appearance dark mode light mode accent color highlight sidebar icon size",
        "com.apple.Lock-Screen-Settings.extension": "lock screen screen saver password require",
        "com.apple.settings.PrivacySecurity.extension": "privacy security permissions full disk access accessibility camera microphone location filevault firewall",
        "com.apple.Sharing-Settings.extension": "sharing file sharing screen sharing remote login ssh airplay receiver computer name hostname",
        "com.apple.Users-Groups-Settings.extension": "users groups accounts guest login options",
        "com.apple.Date-Time-Settings.extension": "date time clock time zone 24-hour",
        "com.apple.Spotlight-Settings.extension": "spotlight search",
        "com.apple.Siri-Settings.extension": "siri apple intelligence dictation",
        "com.apple.Print-Scan-Settings.extension": "printers scanners printer print scan",
        "com.apple.Accessibility-Settings.extension": "accessibility zoom voiceover reduce motion",
        "com.apple.Screen-Time-Settings.extension": "screen time limits downtime",
        "com.apple.SystemProfiler.AboutExtension": "about this mac serial number model version",
        "com.apple.Transfer-Reset-Settings.extension": "transfer reset erase migration",
        "com.apple.AirDrop-Handoff-Settings.extension": "airdrop handoff airplay receiver iphone mirroring",
    ]

    /// Display names for panes whose bundle only has an internal name.
    static let fallbackNames: [String: String] = [
        "com.apple.Battery-Settings.extension": "Battery",
        "com.apple.wifi-settings-extension": "Wi‑Fi",
        "com.apple.Mouse-Settings.extension": "Mouse",
        "com.apple.Trackpad-Settings.extension": "Trackpad",
        "com.apple.ControlCenter-Settings.extension": "Control Center",
        "com.apple.Focus-Settings.extension": "Focus",
        "com.apple.LoginItems-Settings.extension": "Login Items & Extensions",
        "com.apple.Software-Update-Settings.extension": "Software Update",
        "com.apple.Lock-Screen-Settings.extension": "Lock Screen",
        "com.apple.Users-Groups-Settings.extension": "Users & Groups",
        "com.apple.Time-Machine-Settings.extension": "Time Machine",
        "com.apple.Date-Time-Settings.extension": "Date & Time",
        "com.apple.Internet-Accounts-Settings.extension": "Internet Accounts",
        "com.apple.AirDrop-Handoff-Settings.extension": "AirDrop & Handoff",
        "com.apple.Accessibility-Settings.extension": "Accessibility",
        "com.apple.HeadphoneSettings": "Headphones",
        "com.apple.CD-DVD-Settings.extension": "CDs & DVDs",
    ]

    /// Panes to leave out (internal, or not openable by link).
    static let skip: Set<String> = ["com.apple.FollowUpSettings.FollowUpSettingsExtension", "com.apple.Coverage-Settings.extension",
                                    "com.apple.Home.PrivacySettingsExtension", "com.apple.ClassKit-Settings.extension",
                                    "com.apple.Classroom-Settings.extension", "com.apple.SecurityImprovements-Settings.extension"]

    public static func load(languages: [String] = Locale.preferredLanguages, dir: String = extensionsDir) -> [SettingsItem] {
        var out: [SettingsItem] = []
        let fm = FileManager.default
        for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where name.hasSuffix(".appex") {
            let base = dir + "/" + name + "/Contents"
            guard let info = NSDictionary(contentsOfFile: base + "/Info.plist") as? [String: Any],
                  let attrs = info["EXAppExtensionAttributes"] as? [String: Any],
                  attrs["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui",
                  let id = info["CFBundleIdentifier"] as? String, !skip.contains(id) else { continue }
            let sa = attrs["SettingsExtensionAttributes"] as? [String: Any] ?? [:]
            if sa["allowsXAppleSystemPreferencesURLScheme"] as? Bool == false { continue }
            let res = base + "/Resources"
            let langs = ((try? fm.contentsOfDirectory(atPath: res)) ?? []).filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
            let lang = Bundle.preferredLocalizations(from: langs, forPreferences: languages).first ?? "en"

            var paneName = fallbackNames[id]
            if paneName == nil, let lt = NSDictionary(contentsOfFile: res + "/InfoPlist.loctable") as? [String: Any] {
                func name(_ l: String) -> String? { (lt[l] as? [String: Any])?["CFBundleDisplayName"] as? String }
                paneName = name(lang) ?? name("en")
            }
            let pane = paneName ?? (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? id
            let icon = ((info["CFBundleIcons"] as? [String: Any])?["ISGraphicIconConfiguration"] as? [String: Any])?["ISTypeIdentifier"] as? String
            let paneURL = "x-apple.systempreferences:" + id

            var topicWords: [String] = []
            var topics: [SettingsItem] = []
            if let file = sa["searchTermsFileName"] as? String {
                let path = [lang, "en"].map { "\(res)/\($0).lproj/\(file).searchTerms" }.first { fm.fileExists(atPath: $0) }
                if let path, let d = NSDictionary(contentsOfFile: path) as? [String: Any] {
                    for (anchor, v) in d {
                        guard let strings = (v as? [String: Any])?["localizableStrings"] as? [[String: Any]] else { continue }
                        for s in strings {
                            guard let t = s["title"] as? String, !t.isEmpty else { continue }
                            let idx = (s["index"] as? String ?? "").replacingOccurrences(of: ",", with: " ")
                            topicWords.append(t)
                            let url = anchor == "Main" ? paneURL : paneURL + "?" + anchor
                            topics.append(SettingsItem(title: t, pane: pane, url: url, iconType: icon, isPane: false,
                                                       titleFold: Fold.foldBytes(t), keywordFold: Fold.foldBytes(" \(idx) \(t) \(pane) ")))
                        }
                    }
                }
            }
            let extra = extraKeywords[id] ?? ""
            out.append(SettingsItem(title: pane, pane: pane, url: paneURL, iconType: icon, isPane: true, titleFold: Fold.foldBytes(pane),
                                    keywordFold: Fold.foldBytes(" \(extra) \(pane) ")))
            // topics with the same title as the pane add nothing
            out += topics.filter { $0.title.caseInsensitiveCompare(pane) != .orderedSame }
                .sorted { $0.title < $1.title }
        }
        return out
    }

    /// Best matches first. Scores are on the same scale as `Fuzzy` (≥ 500 = strong).
    public static func search(_ items: [SettingsItem], _ query: String, limit: Int = 6) -> [(SettingsItem, Int)] {
        let q = Fold.foldBytes(query.trimmingCharacters(in: .whitespaces))
        guard q.count >= 2 else { return [] }
        let words = query.split(separator: " ").map { Fold.foldBytes(String($0)) }.filter { !$0.isEmpty }
        var out: [(SettingsItem, Int)] = []
        var seen = Set<String>()
        for it in items {
            var s: Int?
            if let f = Fuzzy.score(query: q, target: it.titleFold), f >= 400 { s = f }
            // a pane whose keywords name it beats a passing mention deep inside another pane
            if s == nil, words.allSatisfy({ hasWordPrefix(it.keywordFold, $0) }) { s = it.isPane ? 760 : words.count > 1 ? 560 : 480 }
            if s == nil, q.count >= 4, contains(it.keywordFold, q) { s = 380 }
            guard var score = s else { continue }
            score += it.isPane ? 15 : 0
            // one entry per destination (several topics can open the same place)
            guard seen.insert(it.url + "|" + it.title).inserted else { continue }
            out.append((it, score))
        }
        out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title.count < $1.0.title.count }
        // at most two results from one pane (Accessibility alone has hundreds of topics)
        var perPane: [String: Int] = [:]
        out = out.filter { perPane[$0.0.pane, default: 0] += 1; return perPane[$0.0.pane]! <= 2 }
        return Array(out.prefix(limit))
    }

    private static func hasWordPrefix(_ hay: [UInt8], _ w: [UInt8]) -> Bool {
        guard w.count <= hay.count else { return false }
        var i = 0
        while i + w.count <= hay.count {
            if (i == 0 || hay[i - 1] == 0x20 || hay[i - 1] == 0x2D) && hay[i] == w[0] && Array(hay[i..<i + w.count]) == w { return true }
            i += 1
        }
        return false
    }

    private static func contains(_ hay: [UInt8], _ w: [UInt8]) -> Bool {
        hay.withUnsafeBufferPointer { b in w.withUnsafeBufferPointer { memmem(b.baseAddress, b.count, $0.baseAddress, $0.count) != nil } }
    }
}
