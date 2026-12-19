import Foundation

/// Universal Links（通用链接）服务端在线核验器
/// 检查 `https://<domain>/.well-known/apple-app-site-association`：
/// 1. HTTP 200 且严禁 3xx 重定向（Apple CDN 强制要求）
/// 2. 有效 JSON 结构（兼容传统 `applinks.details[].appID` 与现代 iOS 13+ `appIDs` + `components`）
/// 3. 精确核对 `TeamID.BundleID` 是否匹配
nonisolated enum UniversalLinksVerifierService {
    /// 从 Entitlements 的 associated-domains 列表中提取 `applinks:` 域名
    static func extractApplinksDomains(from associatedDomains: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in associatedDomains {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("applinks:") else { continue }
            let afterPrefix = String(trimmed.dropFirst("applinks:".count))
            let hostPart = afterPrefix.components(separatedBy: "?").first ?? afterPrefix
            let clean = hostPart
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "*.", with: "")
                .lowercased()
            if !clean.isEmpty && !seen.contains(clean) {
                seen.insert(clean)
                result.append(clean)
            }
        }
        return result
    }

    /// 并发核验多个通用链接域名（单个域名 10s 超时，严禁重定向跟随）
    static func verifyAll(domains: [String], expectedAppID: String) async -> [UniversalLinksCheckItem] {
        await withTaskGroup(of: UniversalLinksCheckItem.self) { group in
            for domain in domains {
                group.addTask {
                    await verify(domain: domain, expectedAppID: expectedAppID)
                }
            }
            var items: [UniversalLinksCheckItem] = []
            for await item in group {
                items.append(item)
            }
            return items.sorted { $0.domain < $1.domain }
        }
    }

    static func verify(domain: String, expectedAppID: String) async -> UniversalLinksCheckItem {
        let cleanDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wellKnownURL = "https://\(cleanDomain)/.well-known/apple-app-site-association"
        let rootFallbackURL = "https://\(cleanDomain)/apple-app-site-association"

        let first = await fetchSingleAASA(urlString: wellKnownURL, domain: cleanDomain, expectedAppID: expectedAppID)
        // 按 Apple 官方规范：若 /.well-known 路径返回 404，自动回退校验根目录 /apple-app-site-association
        if first.httpStatus == 404 && !first.redirected {
            let fallback = await fetchSingleAASA(urlString: rootFallbackURL, domain: cleanDomain, expectedAppID: expectedAppID)
            if fallback.succeeded || fallback.jsonValid {
                return fallback
            }
        }
        return first
    }

    private static func fetchSingleAASA(urlString: String, domain: String, expectedAppID: String) async -> UniversalLinksCheckItem {
        guard let url = URL(string: urlString) else {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: urlString,
                httpStatus: nil,
                redirected: false,
                jsonValid: false,
                appIDMatched: false,
                matchedPaths: [],
                summary: "域名格式无效，无法发起在线核验",
                succeeded: false
            )
        }

        let delegate = NoRedirectSessionDelegate()
        let config = URLSessionConfiguration.ephemeral
        if BusinessNetwork.isManaged { config.connectionProxyDictionary = [:] }
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let redirected = (300...399).contains(code) || delegate.didAttemptRedirect
            return parseAASAJSON(
                data: data,
                expectedAppID: expectedAppID,
                domain: domain,
                checkedURL: urlString,
                httpStatus: code,
                redirected: redirected
            )
        } catch {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: urlString,
                httpStatus: nil,
                redirected: false,
                jsonValid: false,
                appIDMatched: false,
                matchedPaths: [],
                summary: "无法连接服务端：\(error.localizedDescription)",
                succeeded: false
            )
        }
    }

    /// 纯函数 AASA JSON 解析与校验（可完全离线单元测试）
    static func parseAASAJSON(
        data: Data,
        expectedAppID: String,
        domain: String,
        checkedURL: String,
        httpStatus: Int,
        redirected: Bool
    ) -> UniversalLinksCheckItem {
        if redirected {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: checkedURL,
                httpStatus: httpStatus,
                redirected: true,
                jsonValid: false,
                appIDMatched: false,
                matchedPaths: [],
                summary: "检测到 HTTP \(httpStatus) 重定向：Apple 通用链接强制要求直接返回 200，不允许跳转。",
                succeeded: false
            )
        }
        guard (200...299).contains(httpStatus) else {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: checkedURL,
                httpStatus: httpStatus,
                redirected: false,
                jsonValid: false,
                appIDMatched: false,
                matchedPaths: [],
                summary: "服务端返回 HTTP \(httpStatus)，未能读取通用链接配置文件。",
                succeeded: false
            )
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let applinks = root["applinks"] as? [String: Any],
              let details = applinks["details"] as? [[String: Any]] else {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: checkedURL,
                httpStatus: httpStatus,
                redirected: false,
                jsonValid: false,
                appIDMatched: false,
                matchedPaths: [],
                summary: "返回内容不是有效的通用链接 JSON（缺少 applinks.details 字段）。",
                succeeded: false
            )
        }

        let target = expectedAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        var matched = false
        var paths: [String] = []

        for entry in details {
            var candidateIDs: [String] = []
            if let single = entry["appID"] as? String {
                candidateIDs.append(single)
            }
            if let multi = entry["appIDs"] as? [String] {
                candidateIDs.append(contentsOf: multi)
            }

            let entryMatched = target.isEmpty || candidateIDs.contains(where: { Self.matchesAppID(pattern: $0, expected: target) })
            if entryMatched {
                matched = true
                if let legacyPaths = entry["paths"] as? [String] {
                    paths.append(contentsOf: legacyPaths)
                }
                if let components = entry["components"] as? [[String: Any]] {
                    for comp in components {
                        if let p = comp["/"] as? String {
                            paths.append(p)
                        }
                    }
                }
            }
        }

        if matched {
            let pathSummary = paths.isEmpty ? "全路径" : paths.prefix(4).joined(separator: ", ")
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: checkedURL,
                httpStatus: httpStatus,
                redirected: false,
                jsonValid: true,
                appIDMatched: true,
                matchedPaths: paths,
                summary: "通用链接配置验证通过（匹配 \(target.isEmpty ? "配置项" : target)，路径：\(pathSummary)）",
                succeeded: true
            )
        } else {
            return UniversalLinksCheckItem(
                domain: domain,
                checkedURL: checkedURL,
                httpStatus: httpStatus,
                redirected: false,
                jsonValid: true,
                appIDMatched: false,
                matchedPaths: [],
                summary: "JSON 格式有效，但未包含当前应用标识「\(target)」，iOS 将无法唤起本 App。",
                succeeded: false
            )
        }
    }

    /// 匹配精确 App ID 或通配 App ID（如 `TEAM123.*`、`*`）
    static func matchesAppID(pattern: String, expected: String) -> Bool {
        let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == e || p == "*" { return true }
        if p.hasSuffix(".*") {
            let prefix = String(p.dropLast(1))
            return e.hasPrefix(prefix)
        }
        return false
    }

    private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _didAttemptRedirect = false
        var didAttemptRedirect: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _didAttemptRedirect
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            lock.lock()
            _didAttemptRedirect = true
            lock.unlock()
            completionHandler(nil)
        }
    }
}
