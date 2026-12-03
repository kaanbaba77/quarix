import Foundation

/// The app's visible name, from Info.plist (CFBundleDisplayName), so a rename is one change there
/// (scripts/release.sh sets it with APP_NAME). Internal names (settings folder, quarix:// links) stay fixed.
enum AppInfo {
    static let name: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Quarix"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    /// Sponsor / donation page (set by scripts/release.sh with SUPPORT_URL); nil hides the menu item.
    static var supportURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "MSSupportURL") as? String).flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil }
    }
}
