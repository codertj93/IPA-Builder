import Foundation

// MARK: - 抓包异常严格白名单脱敏报告（绝不透传正文 / Cookie / 鉴权头 / Query / 本地路径 / 原始异常描述）

nonisolated enum NetworkAnomalyErrorCategory: String, CaseIterable, Identifiable, Sendable {
    case http5xx
    case http4xx
    case timeout
    case tlsFailure
    case connectionReset
    case dnsFailure
    case proxyError
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .http5xx: return "服务端错误 (5xx)"
        case .http4xx: return "客户端错误 (4xx)"
        case .timeout: return "请求或握手超时"
        case .tlsFailure: return "TLS 握手或证书校验失败"
        case .connectionReset: return "连接中断或不可达"
        case .dnsFailure: return "域名解析失败"
        case .proxyError: return "代理转发异常"
        case .other: return "其他网络异常"
        }
    }
}

/// 严格白名单外发结构：仅允许 Method、脱敏 Host/Path、状态码、耗时、固定枚举错误分类与时间戳。
/// 严禁携带原始正文、请求/响应头、Cookie、鉴权字段、完整 URL/Query、`error.localizedDescription`、自由备注或本机路径。
nonisolated struct NetworkAnomalyReport: Sendable, Equatable {
    var method: String
    var redactedHost: String
    var redactedPath: String
    var statusCode: Int?
    var durationMs: Int
    var errorCategory: NetworkAnomalyErrorCategory
    var timestampISO8601: String

    static func from(entry: NetworkCaptureEntry) -> NetworkAnomalyReport {
        let safeMethod = sanitizeMethod(entry.method)
        let safeHost = sanitizeHost(entry.host)
        let safePath = sanitizePath(entry.path)
        let category = classifyError(entry: entry)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return NetworkAnomalyReport(
            method: safeMethod,
            redactedHost: safeHost,
            redactedPath: safePath,
            statusCode: entry.statusCode,
            durationMs: max(0, entry.durationMs),
            errorCategory: category,
            timestampISO8601: formatter.string(from: entry.timestamp)
        )
    }

    /// 渲染最终外发全文（预览弹窗与实际发送到办公群的文本 100% 逐字一致）。
    func renderOutgoingMessage() -> (title: String, markdownBody: String) {
        let title = "接口联调异常告警 · \(errorCategory.title)"
        let statusLine = statusCode.map { "HTTP \($0)" } ?? "无响应状态码"
        let lines: [String] = [
            "- **异常分类**：\(errorCategory.title)",
            "- **请求方式**：`\(method)`",
            "- **目标主机**：`\(redactedHost)`",
            "- **脱敏路径**：`\(redactedPath)`",
            "- **状态码**：\(statusLine)",
            "- **耗时**：\(durationMs) ms",
            "- **发生时间**：\(timestampISO8601)",
            "",
            "> 本消息由 IPA Builder 严格白名单模板生成，已自动剥离正文、Query、Cookie、鉴权头及本机路径。"
        ]
        return (title, lines.joined(separator: "\n"))
    }

    // MARK: - 白名单脱敏与全平台群提及转义

    private static func sanitizeMethod(_ raw: String) -> String {
        let allowed = Set(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "CONNECT"])
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return allowed.contains(upper) ? upper : "REQUEST"
    }

    static func sanitizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let atIdx = host.lastIndex(of: "@") {
            host = String(host[host.index(after: atIdx)...])
        }
        if let cutIdx = host.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            host = String(host[..<cutIdx])
        }
        host = host.filter { $0.isASCII && !$0.isNewline && $0 != "`" }
        return escapeMentions(host.isEmpty ? "<unknown-host>" : String(host.prefix(128)))
    }

    private static let sensitiveParentSegments: Set<String> = [
        "users", "user", "account", "accounts", "profile", "profiles",
        "email", "emails", "phone", "mobile", "session", "sessions",
        "token", "tokens", "secret", "secrets", "password", "auth",
        "key", "keys", "code", "ticket", "tickets", "invite"
    ]

    static func sanitizePath(_ raw: String) -> String {
        // 严格截断 query 与 fragment，防止 URL 参数中透传 token / ticket / code
        var path = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        path = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
        let rawSegments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var sanitized: [String] = []
        sanitized.reserveCapacity(rawSegments.count)
        var previousLower = ""
        for s in rawSegments {
            guard !s.isEmpty else {
                sanitized.append("")
                continue
            }
            if sensitiveParentSegments.contains(previousLower) || looksSensitiveSegment(s) {
                sanitized.append("<redacted>")
            } else {
                let cleaned = s.filter { $0.isASCII && !$0.isNewline && $0 != "`" }
                sanitized.append(String(cleaned.prefix(48)))
            }
            previousLower = s.lowercased()
        }
        let rebuilt = sanitized.joined(separator: "/")
        let normalized = rebuilt.isEmpty ? "/" : (rebuilt.hasPrefix("/") ? rebuilt : "/\(rebuilt)")
        return escapeMentions(String(normalized.prefix(200)))
    }

    private static func looksSensitiveSegment(_ seg: String) -> Bool {
        if UUID(uuidString: seg) != nil { return true }
        if seg.allSatisfy(\.isNumber) { return true }
        if seg.contains("@") || seg.contains("=") || seg.contains("+") || seg.contains("%") { return true }
        if seg.count >= 16, seg.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) {
            let hasDigit = seg.contains(where: \.isNumber)
            let hasLetter = seg.contains(where: \.isLetter)
            if hasDigit && hasLetter { return true }
            if seg.allSatisfy(\.isHexDigit) { return true }
        }
        return false
    }

    /// 强制转义飞书 / 钉钉 / 企业微信 / Slack 所有群提及语法，避免不可信字段触发全员 @all。
    static func escapeMentions(_ text: String) -> String {
        text
            .replacingOccurrences(of: "<at", with: "< at", options: .caseInsensitive)
            .replacingOccurrences(of: "<!", with: "< !")
            .replacingOccurrences(of: "@", with: "@\u{200B}")
    }

    private static func classifyError(entry: NetworkCaptureEntry) -> NetworkAnomalyErrorCategory {
        if entry.kind == .tlsTimeout { return .timeout }
        if entry.kind.isTLSFailure || entry.kind == .localCertificateFailure { return .tlsFailure }
        if let code = entry.statusCode {
            if (500...599).contains(code) { return .http5xx }
            if (400...499).contains(code) { return .http4xx }
        }
        let lowered = (entry.errorMessage ?? "").lowercased()
        if lowered.contains("timeout") || lowered.contains("timed out") || lowered.contains("超时") {
            return .timeout
        }
        if lowered.contains("tls") || lowered.contains("ssl") || lowered.contains("certificate") || lowered.contains("证书") {
            return .tlsFailure
        }
        if lowered.contains("dns") || lowered.contains("host") || lowered.contains("解析") {
            return .dnsFailure
        }
        if lowered.contains("reset") || lowered.contains("refused") || lowered.contains("closed") || lowered.contains("断开") {
            return .connectionReset
        }
        if entry.kind == .incompleteRequest {
            return .proxyError
        }
        return .other
    }
}
