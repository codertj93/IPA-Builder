import Foundation

nonisolated struct AppReleaseInfo: Identifiable, Sendable, Equatable {
    var id: String { tagName }
    var tagName: String
    var version: String
    var title: String
    var releaseNotes: String
    var htmlURL: String
    var dmgDownloadURL: String?
    var publishedAt: String
}

/// 轻量级开源软件更新检查服务：基于 GitHub Releases API，离线/限流时完全静默零打扰
nonisolated enum UpdateCheckService {
    static let latestReleaseAPI = "https://api.github.com/repos/codertj93/IPA-Builder/releases/latest"
    static let releasesPageURL = "https://github.com/codertj93/IPA-Builder/releases/latest"

    static func currentAppVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.5"
    }

    /// 纯语义化版本号比较（支持带 v 前缀，如 v1.0.5 > 1.0.4、1.1.0 > 1.0.9）
    static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        func parse(_ raw: String) -> [Int] {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let core = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let lhs = parse(candidate)
        let rhs = parse(current)
        let count = max(lhs.count, rhs.count)
        for idx in 0..<count {
            let a = idx < lhs.count ? lhs[idx] : 0
            let b = idx < rhs.count ? rhs[idx] : 0
            if a != b { return a > b }
        }
        return false
    }

    static func parseLatestReleaseJSON(_ data: Data) -> AppReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String,
              !tagName.isEmpty else {
            return nil
        }
        let version = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let title = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "IPA Builder \(tagName)"
        let body = (json["body"] as? String) ?? ""
        let htmlURL = (json["html_url"] as? String) ?? releasesPageURL
        let publishedAt = (json["published_at"] as? String) ?? ""

        var dmgURL: String? = nil
        if let assets = json["assets"] as? [[String: Any]] {
            if let dmgAsset = assets.first(where: { ($0["name"] as? String)?.lowercased().hasSuffix(".dmg") == true }) {
                dmgURL = dmgAsset["browser_download_url"] as? String
            }
        }

        return AppReleaseInfo(
            tagName: tagName,
            version: version,
            title: title,
            releaseNotes: body,
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL,
            publishedAt: publishedAt
        )
    }

    static func fetchLatestRelease() async -> AppReleaseInfo? {
        guard let url = URL(string: latestReleaseAPI) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("IPABuilder/\(currentAppVersion())", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return parseLatestReleaseJSON(data)
    }
}
