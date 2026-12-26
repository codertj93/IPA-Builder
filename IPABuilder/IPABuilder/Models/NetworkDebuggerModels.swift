import Foundation

// MARK: - 网络抓包与联调模型（纯内存流量记录 + 本地 Mock 规则持久化）

nonisolated enum NetworkContentTypeFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case json
    case image
    case document
    case media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .json: return "JSON"
        case .image: return "图片"
        case .document: return "网页/脚本"
        case .media: return "流媒体/二进制"
        }
    }
}

nonisolated enum NetworkFocusFilter: String, CaseIterable, Identifiable, Sendable {
    case projectOnly
    case all
    case errorsOnly
    case mockedOnly
    case starredOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projectOnly: return "仅当前工程"
        case .all: return "全部流量"
        case .errorsOnly: return "仅异常"
        case .mockedOnly: return "Mock / 映射"
        case .starredOnly: return "已标星收藏"
        }
    }
}

nonisolated enum NetworkStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case success2xx
    case redirect3xx
    case error4xx
    case error5xx
    case slowOver1s

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部状态"
        case .success2xx: return "2xx 成功"
        case .redirect3xx: return "3xx 跳转"
        case .error4xx: return "4xx 客户端错"
        case .error5xx: return "5xx 服务错"
        case .slowOver1s: return "慢请求 >1s"
        }
    }
}

nonisolated enum NetworkSortColumn: String, CaseIterable, Identifiable, Sendable {
    case time
    case status
    case duration
    case size

    var id: String { rawValue }
}

nonisolated enum NetworkSortDirection: String, Sendable {
    case ascending
    case descending

    mutating func toggle() {
        self = self == .ascending ? .descending : .ascending
    }
}

nonisolated enum NetworkThrottlingProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case disabled
    case good4G
    case slow3G
    case edge2G
    case highLatency

    var id: String { rawValue }

    var title: String {
        switch self {
        case .disabled: return "不限速（正常网络）"
        case .good4G: return "4G 良网（+80ms · 4 MB/s）"
        case .slow3G: return "3G 弱网（+350ms · 100 KB/s）"
        case .edge2G: return "2G 极慢（+1200ms · 25 KB/s）"
        case .highLatency: return "高延迟超时演练（+3000ms）"
        }
    }

    var shortTitle: String {
        switch self {
        case .disabled: return "正常"
        case .good4G: return "4G"
        case .slow3G: return "3G 弱网"
        case .edge2G: return "2G 极慢"
        case .highLatency: return "高延迟"
        }
    }

    var addedLatencyMs: Int {
        switch self {
        case .disabled: return 0
        case .good4G: return 80
        case .slow3G: return 350
        case .edge2G: return 1200
        case .highLatency: return 3000
        }
    }

    /// 模拟下行带宽（KB/s），0 表示不限制带宽仅加延迟
    var bandwidthKBps: Int {
        switch self {
        case .disabled, .highLatency: return 0
        case .good4G: return 4096
        case .slow3G: return 100
        case .edge2G: return 25
        }
    }

    /// 根据响应体积计算需要注入的总延迟（上限 12 秒，防止请求被系统无限挂死）
    func simulatedDelayMs(forPayloadBytes bytes: Int) -> Int {
        guard self != .disabled else { return 0 }
        var total = addedLatencyMs
        if bandwidthKBps > 0 && bytes > 0 {
            let transferMs = Int((Double(bytes) / (Double(bandwidthKBps) * 1024.0)) * 1000.0)
            total += transferMs
        }
        return min(total, 12_000)
    }
}

nonisolated enum NetworkTrafficKind: String, Codable, Sendable, Hashable {
    case http
    case httpsDecrypted
    case httpsTunnel
    case mocked
    case mappedRemote
    case replayed
    case websocket
    case tlsHandshakeFailure
    case tlsCertificateRejected
    case tlsTimeout
    case localCertificateFailure
    case incompleteRequest

    var isTLSFailure: Bool {
        self == .tlsHandshakeFailure || self == .tlsCertificateRejected || self == .tlsTimeout
    }

    var badgeText: String {
        switch self {
        case .http: return "HTTP"
        case .httpsDecrypted: return "HTTPS"
        case .httpsTunnel: return "直连"
        case .mocked: return "MOCK"
        case .mappedRemote: return "映射"
        case .replayed: return "REPLAY"
        case .websocket: return "WS"
        case .tlsHandshakeFailure: return "握手失败"
        case .tlsCertificateRejected: return "证书被拒绝"
        case .tlsTimeout: return "握手超时"
        case .localCertificateFailure: return "签发失败"
        case .incompleteRequest: return "请求不完整"
        }
    }
}

nonisolated struct NetworkCaptureEntry: Identifiable, Sendable, Hashable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var method: String
    var scheme: String
    var host: String
    var port: Int
    var path: String
    var query: String = ""
    var statusCode: Int? = nil
    var statusReason: String = ""
    var durationMs: Int = 0
    var requestHeaders: [(key: String, value: String)] = []
    var requestBodyData: Data = Data()
    var requestBodyTruncated: Bool = false
    var responseHeaders: [(key: String, value: String)] = []
    var responseBodyData: Data = Data()
    var responseBodyTruncated: Bool = false
    var totalResponseBytes: Int64 = 0
    var kind: NetworkTrafficKind = .http
    var clientIP: String = ""
    var matchedMockRuleName: String? = nil
    var mappedRemoteRuleName: String? = nil
    var mappedTargetURL: String? = nil
    var wasBreakpointIntercepted: Bool = false
    var wasThrottled: Bool = false
    var errorMessage: String? = nil
    /// 时间节点标记线：非 nil 时此条在瀑布流中渲染为横向分隔标记行
    var markerLabel: String? = nil
    var sentFrames: [WebSocketFramePreview] = []
    var receivedFrames: [WebSocketFramePreview] = []

    var isMarker: Bool { markerLabel != nil }

    /// 只有原始 HTTP 请求完整时才允许重发，防止将握手诊断当作业务请求。
    var canReplay: Bool {
        guard !isMarker, !requestBodyTruncated, !host.isEmpty,
              ["http", "https"].contains(scheme.lowercased()),
              !["", "CONNECT", "HTTPS"].contains(method.uppercased()) else { return false }
        switch kind {
        case .http, .httpsDecrypted, .mocked, .mappedRemote, .replayed: return true
        case .httpsTunnel, .websocket, .tlsHandshakeFailure, .tlsCertificateRejected,
             .tlsTimeout, .localCertificateFailure, .incompleteRequest: return false
        }
    }

    /// 仅检查前缀和元数据，避免每次筛选都解压整份会话。
    func hasModelCandidate(request: Bool) -> Bool {
        let data = request ? requestBodyData : responseBodyData
        guard !isMarker, !data.isEmpty, data.count <= ModelSample.limit,
              !(request ? requestBodyTruncated : responseBodyTruncated) else { return false }
        let mime = (request ? requestHeaders.first { $0.key.lowercased() == "content-type" }?.value ?? "" : responseContentType).lowercased()
        if mime.contains("html") { return false }
        if mime.contains("json") || mime.contains("xml") || mime.contains("plist") || data.starts(with: [0x1f, 0x8b]) || data.starts(with: "bplist00".utf8) { return true }
        let prefix = String(decoding: data.prefix(128), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.hasPrefix("{") || prefix.hasPrefix("[") || prefix.hasPrefix("<")
    }

    /// - Parameter request: 选择请求体，否则使用响应体。
    /// - Returns: 与抓包列表生命周期独立的可编辑副本。
    /// - Throws: 正文缺失、不完整或格式不可用于推导。
    func modelSnapshot(request: Bool) throws -> String {
        guard hasModelCandidate(request: request) else { throw ModelSample.Failure("请选取完整的请求体或响应体") }
        let data = request ? requestBodyData : responseBodyData
        let type = request ? requestHeaders.first { $0.key.lowercased() == "content-type" }?.value ?? "" : responseContentType
        let decoded = NetworkCaptureStore.decodeBodyPayload(data: data, contentType: type)
        return try decoded.modelText()
    }

    var fullURL: String {
        let defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        let hostPart = defaultPort ? host : "\(host):\(port)"
        if query.isEmpty {
            return "\(scheme)://\(hostPart)\(path)"
        }
        return "\(scheme)://\(hostPart)\(path)?\(query)"
    }

    var isError: Bool {
        if kind.isTLSFailure || errorMessage != nil { return true }
        if let code = statusCode, code >= 400 { return true }
        return false
    }

    var responseContentType: String {
        responseHeaders.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value ?? ""
    }

    var isImageResponse: Bool {
        let ct = responseContentType.lowercased()
        return ct.hasPrefix("image/") && !ct.contains("svg")
    }

    var isJSONResponse: Bool {
        let ct = responseContentType.lowercased()
        if ct.contains("json") { return true }
        if !responseBodyData.isEmpty {
            let trimmed = responseBodyData.prefix(32).drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF })
            if let first = trimmed.first, first == UInt8(ascii: "{") || first == UInt8(ascii: "[") {
                return true
            }
        }
        return false
    }

    func matchesContentTypeFilter(_ filter: NetworkContentTypeFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .json:
            return isJSONResponse
        case .image:
            return isImageResponse
        case .document:
            let ct = responseContentType.lowercased()
            return ct.contains("html") || ct.contains("xml") || ct.contains("javascript") || ct.contains("css") || ct.contains("text/plain")
        case .media:
            let ct = responseContentType.lowercased()
            return ct.contains("video/") || ct.contains("audio/") || ct.contains("mpegurl") || ct.contains("octet-stream") || ct.contains("protobuf") || ct.contains("pdf")
        }
    }

    var formattedSize: String {
        let bytes = max(totalResponseBytes, Int64(responseBodyData.count))
        if bytes <= 0 { return "--" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func == (lhs: NetworkCaptureEntry, rhs: NetworkCaptureEntry) -> Bool {
        lhs.id == rhs.id &&
        lhs.statusCode == rhs.statusCode &&
        lhs.durationMs == rhs.durationMs &&
        lhs.totalResponseBytes == rhs.totalResponseBytes &&
        lhs.kind == rhs.kind &&
        lhs.matchedMockRuleName == rhs.matchedMockRuleName &&
        lhs.mappedRemoteRuleName == rhs.mappedRemoteRuleName &&
        lhs.errorMessage == rhs.errorMessage &&
        lhs.markerLabel == rhs.markerLabel
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

nonisolated struct NetworkMockRule: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isEnabled: Bool = true
    /// 域名匹配（支持空串匹配任意、精确域名或 "*.example.com"）
    var hostPattern: String = ""
    /// 路径匹配（支持精确路径或 "*" 通配符，如 "/api/v2/orders*"）
    var pathPattern: String
    /// 请求方法匹配（空串或 "ALL" 表示任意方法）
    var method: String = "ALL"
    var statusCode: Int = 200
    var delayMs: Int = 0
    var contentType: String = "application/json; charset=utf-8"
    var responseBody: String = "{}"

    enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, hostPattern, pathPattern, method, statusCode, delayMs, contentType, responseBody
    }

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        hostPattern: String = "",
        pathPattern: String,
        method: String = "ALL",
        statusCode: Int = 200,
        delayMs: Int = 0,
        contentType: String = "application/json; charset=utf-8",
        responseBody: String = "{}"
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.hostPattern = hostPattern
        self.pathPattern = pathPattern
        self.method = method
        self.statusCode = statusCode
        self.delayMs = delayMs
        self.contentType = contentType
        self.responseBody = responseBody
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名 Mock 规则"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        hostPattern = try c.decodeIfPresent(String.self, forKey: .hostPattern) ?? ""
        pathPattern = try c.decodeIfPresent(String.self, forKey: .pathPattern) ?? "/"
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "ALL"
        statusCode = try c.decodeIfPresent(Int.self, forKey: .statusCode) ?? 200
        delayMs = try c.decodeIfPresent(Int.self, forKey: .delayMs) ?? 0
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType) ?? "application/json; charset=utf-8"
        responseBody = try c.decodeIfPresent(String.self, forKey: .responseBody) ?? "{}"
    }

    func matches(method reqMethod: String, host reqHost: String, path reqPath: String) -> Bool {
        guard isEnabled else { return false }
        let m = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !m.isEmpty && m != "ALL" && m != reqMethod.uppercased() {
            return false
        }
        let hp = hostPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !hp.isEmpty && !Self.wildcardMatch(pattern: hp, text: reqHost.lowercased()) {
            return false
        }
        let pp = pathPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pp.isEmpty { return true }
        return Self.wildcardMatch(pattern: pp, text: reqPath)
    }

    static func wildcardMatch(pattern: String, text: String) -> Bool {
        if pattern == "*" { return true }
        if !pattern.contains("*") {
            return text == pattern
        }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
        return text.range(of: "^\(escaped)$", options: .regularExpression) != nil
    }
}

nonisolated struct NetworkMapRemoteRule: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isEnabled: Bool = true
    /// 源域名匹配（如 "api.prod.com" 或 "*.prod.com"）
    var sourceHostPattern: String
    /// 源路径匹配（如 "/api/*" 或留空匹配全部路径）
    var sourcePathPattern: String = "*"
    /// 请求方法匹配（"ALL" 或指定方法）
    var method: String = "ALL"
    /// 目标协议（"http" / "https"）
    var targetScheme: String = "http"
    /// 目标主机（如 "127.0.0.1" 或 "test-api.company.com"）
    var targetHost: String
    /// 目标端口（nil 表示使用协议默认端口 80/443）
    var targetPort: Int? = nil
    /// 可选路径前缀替换（留空则保留原路径）
    var targetPathPrefix: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, sourceHostPattern, sourcePathPattern, method, targetScheme, targetHost, targetPort, targetPathPrefix
    }

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        sourceHostPattern: String,
        sourcePathPattern: String = "*",
        method: String = "ALL",
        targetScheme: String = "http",
        targetHost: String,
        targetPort: Int? = nil,
        targetPathPrefix: String = ""
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.sourceHostPattern = sourceHostPattern
        self.sourcePathPattern = sourcePathPattern
        self.method = method
        self.targetScheme = targetScheme
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.targetPathPrefix = targetPathPrefix
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "环境映射规则"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        sourceHostPattern = try c.decodeIfPresent(String.self, forKey: .sourceHostPattern) ?? ""
        sourcePathPattern = try c.decodeIfPresent(String.self, forKey: .sourcePathPattern) ?? "*"
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "ALL"
        targetScheme = try c.decodeIfPresent(String.self, forKey: .targetScheme) ?? "http"
        targetHost = try c.decodeIfPresent(String.self, forKey: .targetHost) ?? "127.0.0.1"
        targetPort = try c.decodeIfPresent(Int.self, forKey: .targetPort)
        targetPathPrefix = try c.decodeIfPresent(String.self, forKey: .targetPathPrefix) ?? ""
    }

    func matches(method reqMethod: String, host reqHost: String, path reqPath: String) -> Bool {
        guard isEnabled else { return false }
        let cleanTarget = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else { return false }
        let m = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !m.isEmpty && m != "ALL" && m != reqMethod.uppercased() {
            return false
        }
        let hp = sourceHostPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !hp.isEmpty else { return false }
        if !NetworkMockRule.wildcardMatch(pattern: hp, text: reqHost.lowercased()) {
            return false
        }
        let pp = sourcePathPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pp.isEmpty || pp == "*" { return true }
        return NetworkMockRule.wildcardMatch(pattern: pp, text: reqPath)
    }

    func rewriteURL(path: String, query: String) -> (urlString: String, hostHeader: String)? {
        let cleanHost = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return nil }
        let scheme = targetScheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "https" ? "https" : "http"
        let effectivePort = targetPort ?? (scheme == "https" ? 443 : 80)
        let isDefaultPort = (scheme == "https" && effectivePort == 443) || (scheme == "http" && effectivePort == 80)
        let hostForURL = cleanHost.contains(":") ? "[\(cleanHost)]" : cleanHost
        let authority = isDefaultPort ? hostForURL : "\(hostForURL):\(effectivePort)"

        let cleanPrefix = targetPathPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let rewrittenPath: String
        if cleanPrefix.isEmpty {
            rewrittenPath = path.hasPrefix("/") ? path : "/\(path)"
        } else {
            let normalizedPrefix = cleanPrefix.hasPrefix("/") ? cleanPrefix : "/\(cleanPrefix)"
            let trimmedPrefix = normalizedPrefix.hasSuffix("/") ? String(normalizedPrefix.dropLast()) : normalizedPrefix
            let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
            rewrittenPath = trimmedPrefix + normalizedPath
        }
        let urlStr = query.isEmpty ? "\(scheme)://\(authority)\(rewrittenPath)" : "\(scheme)://\(authority)\(rewrittenPath)?\(query)"
        return (urlStr, authority)
    }

    var targetSummary: String {
        let scheme = targetScheme.lowercased() == "https" ? "https" : "http"
        if let p = targetPort {
            return "\(scheme)://\(targetHost):\(p)\(targetPathPrefix)"
        }
        return "\(scheme)://\(targetHost)\(targetPathPrefix)"
    }
}

nonisolated struct NetworkBreakpointRule: Identifiable, Codable, Sendable, Hashable {
    var id: UUID = UUID()
    var name: String
    var isEnabled: Bool = true
    var method: String = "ALL"
    var hostPattern: String = ""
    var pathPattern: String = "*"
    var interceptRequest: Bool = true
    var interceptResponse: Bool = true

    enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, method, hostPattern, pathPattern, interceptRequest, interceptResponse
    }

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        method: String = "ALL",
        hostPattern: String = "",
        pathPattern: String = "*",
        interceptRequest: Bool = true,
        interceptResponse: Bool = true
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.method = method
        self.hostPattern = hostPattern
        self.pathPattern = pathPattern
        self.interceptRequest = interceptRequest
        self.interceptResponse = interceptResponse
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名断点规则"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "ALL"
        hostPattern = try c.decodeIfPresent(String.self, forKey: .hostPattern) ?? ""
        pathPattern = try c.decodeIfPresent(String.self, forKey: .pathPattern) ?? "*"
        interceptRequest = try c.decodeIfPresent(Bool.self, forKey: .interceptRequest) ?? true
        interceptResponse = try c.decodeIfPresent(Bool.self, forKey: .interceptResponse) ?? true
    }

    func matches(method reqMethod: String, host reqHost: String, path reqPath: String, isResponse: Bool) -> Bool {
        guard isEnabled else { return false }
        if isResponse {
            guard interceptResponse else { return false }
        } else {
            guard interceptRequest else { return false }
        }
        let m = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !m.isEmpty && m != "ALL" && m != reqMethod.uppercased() {
            return false
        }
        let hp = hostPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !hp.isEmpty && !NetworkMockRule.wildcardMatch(pattern: hp, text: reqHost.lowercased()) {
            return false
        }
        let pp = pathPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pp.isEmpty { return true }
        return NetworkMockRule.wildcardMatch(pattern: pp, text: reqPath)
    }

    var directionBadge: String {
        switch (interceptRequest, interceptResponse) {
        case (true, true): return "请求+响应"
        case (true, false): return "仅请求"
        case (false, true): return "仅响应"
        case (false, false): return "未选阶段"
        }
    }
}

nonisolated struct NetworkRuleBundle: Codable, Sendable {
    var version: Int = 2
    var exportedAt: Date = Date()
    var mockRules: [NetworkMockRule] = []
    var mapRemoteRules: [NetworkMapRemoteRule] = []
    var breakpointRules: [NetworkBreakpointRule] = []

    enum CodingKeys: String, CodingKey {
        case version, exportedAt, mockRules, mapRemoteRules, breakpointRules
    }

    init(
        version: Int = 2,
        exportedAt: Date = Date(),
        mockRules: [NetworkMockRule] = [],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        breakpointRules: [NetworkBreakpointRule] = []
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.mockRules = mockRules
        self.mapRemoteRules = mapRemoteRules
        self.breakpointRules = breakpointRules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        mockRules = try c.decodeIfPresent([NetworkMockRule].self, forKey: .mockRules) ?? []
        mapRemoteRules = try c.decodeIfPresent([NetworkMapRemoteRule].self, forKey: .mapRemoteRules) ?? []
        breakpointRules = try c.decodeIfPresent([NetworkBreakpointRule].self, forKey: .breakpointRules) ?? []
    }
}

nonisolated struct LANInterfaceOption: Identifiable, Sendable, Hashable {
    var id: String { "\(name):\(ipAddress)" }
    var name: String
    var displayName: String
    var ipAddress: String
    var isPrimaryWiFi: Bool
}

/// 只保存帧元信息与有限文本，不将原始载荷写入 HAR 或持久化状态。
nonisolated struct WebSocketFramePreview: Sendable, Hashable {
    let label: String
    let length: Int
    let text: String?
}
