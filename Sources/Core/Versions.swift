import Foundation

/// Version numbers and GitHub "latest release" replies, for the update check.
public enum Versions {
    public struct Release {
        public let version: String
        public let page: URL
        public let dmg: URL?
    }

    /// "1.10.0" > "1.9", "2.0" > "1.9.9", "1.2" == "1.2.0"
    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Reads https://api.github.com/repos/<owner>/<repo>/releases (newest first; pre-releases included, drafts skipped)
    /// or a single release object.
    public static func parseGitHubRelease(_ d: Data) -> Release? {
        let json = try? JSONSerialization.jsonObject(with: d)
        let objects = (json as? [[String: Any]]) ?? (json as? [String: Any]).map { [$0] } ?? []
        guard let o = objects.first(where: { ($0["draft"] as? Bool) != true }),
              let tag = o["tag_name"] as? String, let page = (o["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let dmg = (o["assets"] as? [[String: Any]])?.compactMap { $0["browser_download_url"] as? String }
            .first { $0.lowercased().hasSuffix(".dmg") }.flatMap(URL.init(string:))
        let v = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        return Release(version: v, page: page, dmg: dmg)
    }
}
