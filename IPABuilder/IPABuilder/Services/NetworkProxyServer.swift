import Foundation
import Network
import Security
import Darwin

/// 原生 iOS App 网络调试代理与本地 Mock 引擎（纯 Swift Network.framework，零外部运行时依赖）
/// 能力：
/// 1. 智能物理网卡识别（优先 en0/en1，自动降权 VPN utun / 198.18.*）与端口自动回退（8888-8899）
/// 2. 内置 `/setup`、`/ca`、`/health` iPhone 扫码引导与自检页
/// 3. 双模式 HTTPS：透明隧道透传 vs 用户显式信任本机开发根证书后的 HTTPS 明文解码
/// 4. 金融/支付/苹果系统域名默认直连放行，绝不触碰敏感流量
/// 5. 本地 API Mock（命中即响应 + 延迟模拟）与安全请求重放（Replay）
actor NetworkProxyServer {
    static let maxCaptureBodyBytes = 4 * 1024 * 1024 // 4 MB 单条正文完整内存预览上限

    /// 默认直连放行（不解密）的系统级证书锁定（SSL Pinning）与金融支付域名
    /// 覆盖苹果全球及中国大陆区（云上贵州 `.com.cn`）系统服务，避免后台系统进程触发 `-9816` 证书锁定刷屏。
    static let defaultBypassDomains: [String] = [
        // 苹果系统与 iCloud（全球 + 中国大陆区云上贵州）
        "*.apple.com",
        "*.apple.com.cn",
        "*.icloud.com",
        "*.icloud.com.cn",
        "*.icloud-content.com",
        "*.icloud-content.com.cn",
        "*.mzstatic.com",
        "*.mzstatic.com.cn",
        "*.cdn-apple.com",
        "*.cdn-apple.com.cn",
        "*.apple-cloudkit.com",
        "*.apple-dns.net",
        "*.aaplimg.com",
        "*.me.com",
        "*.push-apple.com.akadns.net",
        // 金融与支付类敏感域名
        "*.wx.qq.com",
        "*.tenpay.com",
        "*.alipay.com",
        "*.alipay.com.cn",
        "*.alipayobjects.com",
        "*.unionpay.com",
        "*.unionpay.com.cn",
        "*.95516.com",
        "*.cmbchina.com",
        "*.icbc.com.cn",
        "*.ccb.com",
        "*.abchina.com",
        "*.bankcomm.com",
        "*.boc.cn"
    ]

    enum ProxyError: LocalizedError {
        case failedToBindPort(String)

        var errorDescription: String? {
            switch self {
            case .failedToBindPort(let detail):
                return "无法启动本地代理端口：\(detail)"
            }
        }
    }

    private let caManager: LocalDevCAManager
    private let queue = DispatchQueue(label: "com.ipabuilder.networkproxy", qos: .userInitiated)
    private var listener: NWListener?
    private var relayPool: SharedUpstreamRelayPool?
    private var proxyGeneration: UInt64 = 0
    private var activeUploadTasks: [UUID: Task<UploadResult?, Never>] = [:]
    private var activeConnections: [UUID: NWConnection] = [:]
    private var boundPort: UInt16 = 8888

    private var decryptHTTPS: Bool = true
    private var decryptionHosts: Set<String>?
    private var mockRules: [NetworkMockRule] = []
    private var mapRemoteRules: [NetworkMapRemoteRule] = []
    private var breakpointRules: [NetworkBreakpointRule] = []
    private var breakpointQueue: BreakpointQueueStore? = nil
    private var userBypassDomains: [String] = []
    private var throttlingProfile: NetworkThrottlingProfile = .disabled
    private var throttlingScopedHosts: [String] = []
    private var localIPAddresses: Set<String> = ["127.0.0.1", "localhost"]
    private var onCapture: (@Sendable (NetworkCaptureEntry) -> Void)?
    private var onClientActivity: (@Sendable (String) -> Void)?
    private var onCertDownload: (@Sendable (String) -> Void)?

    init(caManager: LocalDevCAManager) {
        self.caManager = caManager
    }

    func setCaptureHandler(_ handler: @escaping @Sendable (NetworkCaptureEntry) -> Void) {
        self.onCapture = handler
    }

    func setClientActivityHandler(_ handler: @escaping @Sendable (String) -> Void) {
        self.onClientActivity = handler
    }

    func setCertDownloadHandler(_ handler: @escaping @Sendable (String) -> Void) {
        self.onCertDownload = handler
    }

    /// 标准 RFC 9110 HTTP 状态短语（修正 Foundation `HTTPURLResponse.localizedString(forStatusCode: 200)` 返回 "no error" 的怪异文案）
    static func standardHTTPReasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 100: return "Continue"
        case 101: return "Switching Protocols"
        case 200: return "OK"
        case 201: return "Created"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 307: return "Temporary Redirect"
        case 308: return "Permanent Redirect"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 422: return "Unprocessable Entity"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 504: return "Gateway Timeout"
        default:
            return HTTPURLResponse.localizedString(forStatusCode: statusCode).capitalized
        }
    }

    func setBreakpointQueue(_ queue: BreakpointQueueStore?) {
        self.breakpointQueue = queue
    }

    func updateConfiguration(
        decryptHTTPS: Bool,
        mockRules: [NetworkMockRule],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        breakpointRules: [NetworkBreakpointRule] = [],
        userBypassDomains: [String],
        throttlingProfile: NetworkThrottlingProfile = .disabled,
        throttlingScopedHosts: [String] = [],
        decryptionHosts: Set<String>? = nil
    ) {
        self.decryptionHosts = decryptionHosts
        self.decryptHTTPS = decryptHTTPS
        self.mockRules = mockRules
        self.mapRemoteRules = mapRemoteRules
        self.breakpointRules = breakpointRules
        self.userBypassDomains = userBypassDomains
        self.throttlingProfile = throttlingProfile
        self.throttlingScopedHosts = throttlingScopedHosts
    }

    private static func shouldKeepAlive(head: ParsedHTTPRequestHead) -> Bool {
        let connHeader = (head.headerValue("Connection") ?? head.headerValue("Proxy-Connection") ?? "").lowercased()
        if connHeader.contains("close") { return false }
        if head.httpVersion.uppercased().contains("1.0") {
            return connHeader.contains("keep-alive")
        }
        return true
    }

    private static func isWebSocketUpgrade(head: ParsedHTTPRequestHead) -> Bool {
        head.headerValue("Upgrade")?.lowercased().contains("websocket") == true
    }

    private func shouldApplyThrottling(toHost host: String) -> Bool {
        guard throttlingProfile != .disabled else { return false }
        if throttlingScopedHosts.isEmpty { return true }
        let lower = host.lowercased()
        return throttlingScopedHosts.contains { pattern in
            let clean = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !clean.isEmpty && (lower == clean || lower.hasSuffix(".\(clean)") || NetworkMockRule.wildcardMatch(pattern: clean, text: lower))
        }
    }

    func start(preferredPort: UInt16 = 8888) async throws -> UInt16 {
        await stop()
        let candidates: [UInt16] = [preferredPort] + (UInt16(8888)...UInt16(8899)).filter { $0 != preferredPort }
        var lastErr = "端口均被占用"
        for port in candidates {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let newListener = try NWListener(using: params, on: nwPort)
                let startedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
                    let settled = StateBox(false)
                    newListener.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if settled.claim() {
                                let actual = newListener.port?.rawValue ?? port
                                continuation.resume(returning: actual)
                            }
                        case .failed(let error):
                            if settled.claim() {
                                continuation.resume(throwing: ProxyError.failedToBindPort(error.localizedDescription))
                            }
                        case .cancelled:
                            if settled.claim() {
                                continuation.resume(throwing: ProxyError.failedToBindPort("监听已取消"))
                            }
                        default:
                            break
                        }
                    }
                    newListener.newConnectionHandler = { [weak self] conn in
                        Task { await self?.handleClientConnection(conn) }
                    }
                    newListener.start(queue: self.queue)
                }
                self.listener = newListener
                self.boundPort = startedPort
                self.proxyGeneration &+= 1
                self.relayPool = SharedUpstreamRelayPool(generation: self.proxyGeneration)
                let discoveredIPs = Self.discoverLANInterfaces().map(\.ipAddress)
                self.localIPAddresses = Set(["127.0.0.1", "localhost", "::1"] + discoveredIPs)
                return startedPort
            } catch {
                lastErr = error.localizedDescription
            }
        }
        throw ProxyError.failedToBindPort(lastErr)
    }

    func stop() async {
        // 严格按序关停：1) 推进代次并拒绝新任务 → 2) 停止监听 → 3) 取消活跃连接与上传流 → 4) 销毁当前代次共享代理池
        proxyGeneration &+= 1
        let poolToShutdown = relayPool
        relayPool = nil

        listener?.cancel()
        listener = nil

        for (_, conn) in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()

        for (_, uploadTask) in activeUploadTasks {
            uploadTask.cancel()
        }
        activeUploadTasks.removeAll()

        breakpointQueue?.cancelAllPendingForShutdown()
        poolToShutdown?.shutdownAndInvalidate()
    }

    // MARK: - 局域网物理网卡智能识别（纯函数可单测）

    static func discoverLANInterfaces() -> [LANInterfaceOption] {
        var raw: [(name: String, address: String)] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") {
                        raw.append((name: name, address: ip))
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return rankLANInterfaces(raw)
    }

    static func rankLANInterfaces(_ raw: [(name: String, address: String)]) -> [LANInterfaceOption] {
        var seen = Set<String>()
        var options: [LANInterfaceOption] = []
        for item in raw {
            let key = "\(item.name)|\(item.address)"
            if seen.contains(key) { continue }
            seen.insert(key)

            let lower = item.name.lowercased()
            let isVirtual = lower.hasPrefix("utun")
                || lower.hasPrefix("awdl")
                || lower.hasPrefix("llw")
                || lower.hasPrefix("bridge")
                || lower.hasPrefix("pdp_")
                || item.address.hasPrefix("198.18.")
                || item.address.hasPrefix("198.19.")
            let isPhysical = lower.hasPrefix("en") && !isVirtual

            let label: String
            if lower == "en0" {
                label = "Wi-Fi / 主网卡 (en0)"
            } else if isPhysical {
                label = "物理局域网 (\(item.name))"
            } else if item.address.hasPrefix("198.18.") || lower.hasPrefix("utun") {
                label = "虚拟代理网卡 (\(item.name) · 仅本机)"
            } else {
                label = "网络接口 (\(item.name))"
            }

            options.append(LANInterfaceOption(
                name: item.name,
                displayName: label,
                ipAddress: item.address,
                isPrimaryWiFi: isPhysical
            ))
        }
        return options.sorted { lhs, rhs in
            if lhs.isPrimaryWiFi != rhs.isPrimaryWiFi {
                return lhs.isPrimaryWiFi
            }
            if lhs.name == "en0" { return true }
            if rhs.name == "en0" { return false }
            return lhs.name < rhs.name
        }
    }

    // MARK: - 域名绕过策略（纯函数可单测）

    static func shouldBypassDecryption(
        host: String,
        decryptHTTPS: Bool,
        userBypassDomains: [String],
        decryptionHosts: Set<String>? = nil
    ) -> Bool {
        guard decryptHTTPS else { return true }
        let lowerHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let decryptionHosts, !decryptionHosts.contains(lowerHost) { return true }
        let combined = defaultBypassDomains + userBypassDomains
        for pattern in combined {
            let clean = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if clean.isEmpty { continue }
            if NetworkMockRule.wildcardMatch(pattern: clean, text: lowerHost) {
                return true
            }
            if clean.hasPrefix("*.") {
                let root = String(clean.dropFirst(2))
                if lowerHost == root { return true }
            }
        }
        return false
    }

    // MARK: - HTTP 头解析（纯函数可单测）

    nonisolated struct ParsedHTTPRequestHead: Sendable, Equatable {
        var method: String
        var target: String
        var httpVersion: String
        var headers: [(key: String, value: String)]
        var bodyStartIndex: Int

        func headerValue(_ name: String) -> String? {
            headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
        }

        static func == (lhs: ParsedHTTPRequestHead, rhs: ParsedHTTPRequestHead) -> Bool {
            lhs.method == rhs.method &&
            lhs.target == rhs.target &&
            lhs.httpVersion == rhs.httpVersion &&
            lhs.bodyStartIndex == rhs.bodyStartIndex &&
            lhs.headers.count == rhs.headers.count
        }
    }

    static func parseHTTPRequestHead(_ data: Data) -> ParsedHTTPRequestHead? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let range = data.range(of: separator) else { return nil }
        let headData = data.subdata(in: 0..<range.lowerBound)
        guard let headString = String(data: headData, encoding: .utf8) ?? String(data: headData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = headString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        guard parts[0].utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = parts.count >= 3 ? String(parts[2]) : "HTTP/1.1"

        var headers: [(key: String, value: String)] = []
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    headers.append((key: key, value: val))
                }
            }
        }
        return ParsedHTTPRequestHead(
            method: method,
            target: target,
            httpVersion: version,
            headers: headers,
            bodyStartIndex: range.upperBound
        )
    }

    // MARK: - 内置自检与证书引导路径匹配（兼容直连相对路径 + 代理绝对 URL + ipa.local 快捷域名）

    static func matchBuiltinSetupPath(
        target: String,
        hostHeader: String?,
        boundPort: UInt16,
        localIPs: Set<String>
    ) -> String? {
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedPaths: Set<String> = ["/", "/setup", "/ca", "/ssl", "/ipabuilder-devca.cer", "/health"]

        if trimmedTarget.hasPrefix("/") {
            let purePath = (trimmedTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/").lowercased()
            if purePath == "/ssl" || purePath == "/ipabuilder-devca.cer" { return "/ca" }
            return allowedPaths.contains(purePath) ? purePath : nil
        }

        // 当 iPhone 已开启 HTTP 代理后访问引导页时，Safari 会发送绝对 URL（例如 GET http://192.168.31.156:8888/setup）
        if let comps = URLComponents(string: trimmedTarget),
           let host = comps.host?.lowercased(), !host.isEmpty {
            let purePath = comps.path.isEmpty ? "/" : comps.path.lowercased()
            let port = comps.port ?? 80
            let isMagicHost = host == "ipa.local" || host == "ipabuilder.local"
            let isSelfProxy = localIPs.contains(host) && port == Int(boundPort)
            if isMagicHost || isSelfProxy {
                if purePath == "/ssl" || purePath == "/ca" || purePath == "/ipabuilder-devca.cer" { return "/ca" }
                if purePath == "/health" { return "/health" }
                return "/setup"
            }
        }

        if let hostRaw = hostHeader?.lowercased() {
            let hostOnly = hostRaw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            if hostOnly == "ipa.local" || hostOnly == "ipabuilder.local" {
                return "/setup"
            }
        }
        return nil
    }

    // MARK: - 连接处理主流程

    private func handleClientConnection(_ connection: NWConnection) {
        let connID = UUID()
        activeConnections[connID] = connection
        let bpQueueRef = breakpointQueue
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                bpQueueRef?.cancelAll(forConnectionID: connID)
            default:
                break
            }
        }
        connection.start(queue: queue)

        let clientIP = extractClientIP(from: connection.endpoint)

        Task {
            defer {
                breakpointQueue?.cancelAll(forConnectionID: connID)
                connection.cancel()
                self.removeConnection(connID)
            }
            // HTTP/1.1 Keep-Alive 持久连接复用：单条 TCP 连接可连续服务多条请求，显著降低延迟与建连抖动
            var handledCount = 0
            var reportedClientActivity = false
            var readBuffer = Data()
            while handledCount < 100 && !Task.isCancelled {
                let idleTimeout: Double = handledCount == 0 ? 12 : 25
                guard let initial = await Self.readHTTPRequest(from: connection, buffer: &readBuffer, headTimeoutSeconds: idleTimeout) else { break }
                handledCount += 1
                let head = initial.head

                if initial.upload != nil && (head.method == "CONNECT" || Self.isWebSocketUpgrade(head: head)) { break }
                if head.method == "CONNECT" {
                    if !reportedClientActivity && !clientIP.isEmpty {
                        reportedClientActivity = true
                        onClientActivity?(clientIP)
                    }
                    await handleConnectTunnel(
                        connection: connection,
                        connectionID: connID,
                        head: head,
                        clientIP: clientIP
                    )
                    break
                } else if let builtinPath = Self.matchBuiltinSetupPath(
                    target: head.target,
                    hostHeader: head.headerValue("Host"),
                    boundPort: boundPort,
                    localIPs: localIPAddresses
                ) {
                    // R2.3：本机 /health 自检绝不计入客户端连接实证统计
                    if builtinPath != "/health", !reportedClientActivity, !clientIP.isEmpty {
                        reportedClientActivity = true
                        onClientActivity?(clientIP)
                    }
                    await handleBuiltinSetupRequest(connection: connection, path: builtinPath, clientIP: clientIP)
                    break
                } else if Self.isWebSocketUpgrade(head: head) {
                    if !reportedClientActivity && !clientIP.isEmpty {
                        reportedClientActivity = true
                        onClientActivity?(clientIP)
                    }
                    let resolved = Self.resolveTargetURL(
                        target: head.target,
                        scheme: "http",
                        fallbackHost: head.headerValue("Host") ?? "",
                        fallbackPort: 80
                    )
                    await handleWebSocketUpgrade(
                        clientConn: connection,
                        prefetched: readBuffer,
                        head: head,
                        host: resolved.host,
                        port: resolved.port,
                        path: resolved.path,
                        query: resolved.query,
                        useTLSUpstream: false,
                        clientIP: clientIP
                    )
                    break
                } else {
                    if !reportedClientActivity && !clientIP.isEmpty {
                        reportedClientActivity = true
                        onClientActivity?(clientIP)
                    }
                    let keepAlive = Self.shouldKeepAlive(head: head)
                    let canContinue = await handlePlainHTTPProxy(
                        connection: connection,
                        connectionID: connID,
                        head: head,
                        body: initial.body, upload: initial.upload, tail: &readBuffer,
                        scheme: "http",
                        defaultHost: head.headerValue("Host") ?? "",
                        defaultPort: 80,
                        clientIP: clientIP,
                        keepAlive: keepAlive
                    )
                    if !keepAlive || !canContinue { break }
                }
            }
        }
    }

    private func removeConnection(_ id: UUID) {
        activeConnections.removeValue(forKey: id)
    }

    private func extractClientIP(from endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, _) = endpoint {
            var raw = "\(host)"
            if raw.hasPrefix("::ffff:") {
                raw = String(raw.dropFirst("::ffff:".count))
            }
            if let pct = raw.firstIndex(of: "%") {
                raw = String(raw[..<pct])
            }
            return raw
        }
        return ""
    }

    /// 解析 `host:port` 或 IPv6 `[addr]:port`（纯函数可单测）
    static func parseHostPort(_ authority: String, defaultPort: Int) -> (host: String, port: Int) {
        let trimmed = authority.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", defaultPort) }
        if trimmed.hasPrefix("[") {
            if let closeIdx = trimmed.firstIndex(of: "]") {
                let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
                let afterBracket = trimmed[trimmed.index(after: closeIdx)...]
                if afterBracket.hasPrefix(":"), let p = Int(afterBracket.dropFirst()), (1...65535).contains(p) {
                    return (host, p)
                }
                return (host, defaultPort)
            }
        }
        if let lastColon = trimmed.lastIndex(of: ":"),
           trimmed.firstIndex(of: ":") == lastColon,
           let p = Int(trimmed[trimmed.index(after: lastColon)...]),
           (1...65535).contains(p) {
            return (String(trimmed[..<lastColon]), p)
        }
        return (trimmed, defaultPort)
    }

    // MARK: - 内置 iPhone 扫码引导与自检页（/setup, /ca, /health）

    private func handleBuiltinSetupRequest(connection: NWConnection, path: String, clientIP: String) async {
        if path == "/health" {
            let appVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
            let body = Data("{\"status\":\"ok\",\"app\":\"IPA Builder\",\"version\":\"\(appVer)\"}".utf8)
            await Self.sendRawHTTPResponse(
                connection: connection,
                statusCode: 200,
                reason: "OK",
                contentType: "application/json; charset=utf-8",
                extraHeaders: [("Access-Control-Allow-Origin", "*")],
                body: body
            )
            return
        }

        if path == "/ca" {
            if let ca = try? await caManager.ensureRootCA() {
                onCertDownload?(clientIP)
                // 关键：严禁附加 Content-Disposition: attachment！
                // iOS 13+ Safari 遇到 attachment 会把 .cer 存进「文件」App，而使用标准 application/x-x509-ca-cert（无 attachment）
                // 才能立即弹出 iOS 原生「此网站正尝试下载一个配置描述文件，您要允许吗？」系统安装对话框。
                // 同时附加 Cache-Control: no-store，确保用户重置根证书后 Safari 不会命中旧证书缓存。
                await Self.sendRawHTTPResponse(
                    connection: connection,
                    statusCode: 200,
                    reason: "OK",
                    contentType: "application/x-x509-ca-cert",
                    extraHeaders: [
                        ("Cache-Control", "no-store, no-cache, must-revalidate"),
                        ("Pragma", "no-cache")
                    ],
                    body: ca.certDERData
                )
            } else {
                await Self.sendRawHTTPResponse(
                    connection: connection,
                    statusCode: 500,
                    reason: "Internal Server Error",
                    contentType: "text/plain; charset=utf-8",
                    extraHeaders: [],
                    body: Data("无法签发本机联调根证书，请返回 Mac 端重试。".utf8)
                )
            }
            return
        }

        // `/setup` 或 `/`
        let html = """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>IPA Builder 真机联调配置</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 0; padding: 24px 18px; background: #f5f7fb; color: #1c1e21; }
            .card { max-width: 460px; margin: 0 auto; background: #fff; border-radius: 16px; padding: 22px; box-shadow: 0 8px 28px rgba(0,0,0,0.06); }
            .badge { display: inline-block; background: #e8f8ee; color: #118a43; font-weight: 600; font-size: 13px; padding: 5px 10px; border-radius: 999px; }
            h1 { font-size: 20px; margin: 12px 0 6px; }
            p { font-size: 14px; line-height: 1.6; color: #525866; margin: 6px 0; }
            .btn { display: block; text-align: center; background: #007aff; color: #fff; text-decoration: none; font-weight: 600; font-size: 15px; padding: 13px 16px; border-radius: 12px; margin: 16px 0; }
            .step { background: #f7f8fa; border-radius: 10px; padding: 12px 14px; margin-top: 10px; font-size: 13.5px; line-height: 1.55; }
            .step b { color: #111; }
            @media (prefers-color-scheme: dark) {
              body { background: #0e1015; color: #f2f4f8; }
              .card { background: #181b22; box-shadow: 0 8px 28px rgba(0,0,0,0.45); }
              .badge { background: #143624; color: #5ce08b; }
              p { color: #a5adbd; }
              .step { background: #20242e; color: #d5dbe6; }
              .step b { color: #fff; }
            }
          </style>
        </head>
        <body>
          <div class="card">
            <span class="badge">✅ 局域网代理通道已连通</span>
            <h1>安装 IPA Builder 联调证书</h1>
            <p>仅用于查看当前 Mac 联调中的 HTTPS 请求与返回数据。联调结束后，请记得关闭 iPhone Wi-Fi 代理。</p>
            <a class="btn" href="/IPABuilder-DevCA.cer">1. 下载并安装联调证书 (.cer)</a>
            <p style="font-size:12.5px; color:#d97706; margin-top:-6px;">提示：请使用 iPhone 系统自带 <b>Safari 浏览器</b>打开本页（微信/钉钉内置浏览器无法下载系统描述文件）。</p>
            <div class="step"><b>第 2 步 · 安装描述文件</b><br/>打开 iPhone「设置」› 顶部「已下载描述文件」› 点击右上角「安装」。</div>
            <div class="step"><b>第 3 步 · 开启完全信任（最关键，缺此步无法解密 HTTPS）</b><br/>打开 iPhone「设置」›「通用」›「关于本机」› 滑到最底部「证书信任设置」› 打开 <b>IPA Builder Dev CA</b> 开关并点「继续」。</div>
            <div class="step" style="margin-top:12px;">
              <b>通道连通性自检</b><br/>
              <span id="pingStatus" style="color:#666;">点击下方按钮确认手机与 Mac 代理通道畅通</span><br/>
              <button onclick="checkHealth()" style="margin-top:8px;padding:8px 14px;border-radius:8px;border:none;background:#e5e7eb;color:#111;font-weight:600;font-size:13px;">测试通道连通性</button>
            </div>
            <script>
              function checkHealth(){
                var el=document.getElementById('pingStatus');
                el.textContent='正在检测...';
                fetch('/health').then(function(r){return r.json();}).then(function(){
                  el.style.color='#16a34a';
                  el.textContent='✅ 通道完全畅通！完成上面 3 步后回到 App 刷新即可抓包。';
                }).catch(function(){
                  el.style.color='#dc2626';
                  el.textContent='❌ 通道未响应，请确认 Mac 端已开启抓包且与手机在同一 Wi-Fi。';
                });
              }
            </script>
          </div>
        </body>
        </html>
        """
        await Self.sendRawHTTPResponse(
            connection: connection,
            statusCode: 200,
            reason: "OK",
            contentType: "text/html; charset=utf-8",
            extraHeaders: [],
            body: Data(html.utf8)
        )
    }

    // MARK: - HTTP 明文代理 & Mock 拦截

    @discardableResult
    private func handlePlainHTTPProxy(
        connection: NWConnection,
        connectionID: UUID = UUID(),
        head: ParsedHTTPRequestHead,
        body: Data, upload: UploadFraming?, tail: inout Data,
        scheme: String,
        defaultHost: String,
        defaultPort: Int,
        clientIP: String,
        keepAlive: Bool = false
    ) async -> Bool {
        let start = Date()
        let resolved = Self.resolveTargetURL(
            target: head.target,
            scheme: scheme,
            fallbackHost: defaultHost,
            fallbackPort: defaultPort
        )
        let host = resolved.host
        let port = resolved.port
        let path = resolved.path
        let query = resolved.query

        var preview = body
        var truncated = false
        // 1. 优先命中本地 Mock 规则
        if let matchedRule = mockRules.first(where: { $0.matches(method: head.method, host: host, path: path) }) {
            if let upload {
                guard let received = await Self.transferUpload(connection, body, upload, sink: nil) else { return false }
                preview = received.preview
                truncated = received.truncated
                tail = received.tail
            }
            if matchedRule.delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(min(matchedRule.delayMs, 30_000)))
            }
            let mockBody = Data(matchedRule.responseBody.utf8)
            let reason = Self.standardHTTPReasonPhrase(for: matchedRule.statusCode)
            let sentOK = await Self.sendRawHTTPResponse(
                connection: connection,
                statusCode: matchedRule.statusCode,
                reason: reason,
                contentType: matchedRule.contentType,
                extraHeaders: [("X-IPA-Builder-Mock", matchedRule.name)],
                body: mockBody,
                keepAlive: keepAlive
            )
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let entry = NetworkCaptureEntry(
                timestamp: start,
                method: head.method,
                scheme: scheme,
                host: host,
                port: port,
                path: path,
                query: query,
                statusCode: matchedRule.statusCode,
                statusReason: reason,
                durationMs: elapsed,
                requestHeaders: head.headers,
                requestBodyData: Data(preview.prefix(Self.maxCaptureBodyBytes)), requestBodyTruncated: truncated,
                responseHeaders: [
                    ("Content-Type", matchedRule.contentType),
                    ("X-IPA-Builder-Mock", matchedRule.name)
                ],
                responseBodyData: Data(mockBody.prefix(Self.maxCaptureBodyBytes)),
                responseBodyTruncated: mockBody.count > Self.maxCaptureBodyBytes,
                totalResponseBytes: Int64(mockBody.count),
                kind: .mocked,
                clientIP: clientIP,
                matchedMockRuleName: matchedRule.name
            )
            onCapture?(entry)
            return keepAlive && sentOK
        }

        // 2. 防止代理自我回环（例如 Mac 系统代理指向本机代理端口时导致无限递归）
        if localIPAddresses.contains(host.lowercased()) && port == Int(boundPort) {
            _ = await Self.sendRawHTTPResponse(
                connection: connection,
                statusCode: 400,
                reason: "Bad Request",
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [],
                body: Data("已拦截代理自我回环请求（目标指向 IPA Builder 本地监听端口）".utf8),
                keepAlive: false
            )
            return false
        }

        // 2.5 实时请求断点拦截（执行顺序：本地 Mock > 请求断点 > Map Remote 重评 > 上游转发 > 响应断点）
        // 严格按一期线级边界：检查原始 Transfer-Encoding 头而非 upload == nil，统一旁路 chunked/压缩/流式/超限体
        var effectiveMethod = head.method
        var effectiveHeaders = head.headers
        var effectiveBody = body
        var effectiveFullURL = resolved.fullURL
        var effectiveHost = host
        var effectivePort = port
        var effectivePath = path
        var effectiveQuery = query
        var effectiveScheme = scheme
        var didInterceptRequestBreakpoint = false

        if let bpQueue = breakpointQueue,
           bpQueue.isActivelyIntercepting,
           let reqRule = breakpointRules.first(where: { $0.matches(method: head.method, host: host, path: path, isResponse: false) }),
           BreakpointHTTPValidator.isRequestEligible(
               method: head.method,
               headers: head.headers,
               body: body,
               hasStreamingUpload: upload != nil
           ) {
            let bpOutcome = await bpQueue.awaitRequestDecisionWithTelemetry(
                ruleID: reqRule.id,
                ruleName: reqRule.name,
                connectionID: connectionID,
                method: head.method,
                scheme: scheme,
                host: host,
                port: port,
                path: path,
                urlString: resolved.fullURL,
                headers: head.headers,
                bodyText: String(data: body, encoding: .utf8) ?? ""
            )
            didInterceptRequestBreakpoint = bpOutcome.wasIntercepted
            switch bpOutcome.decision {
            case .abort:
                // 中止请求时直接关闭连接，避免 Keep-Alive 流错位
                return false
            case .passThrough:
                break
            case .modified(let edit):
                if let validated = try? BreakpointHTTPValidator.validateAndNormalizeRequestEdit(
                    edit,
                    originalHost: host,
                    originalPort: port,
                    originalScheme: scheme
                ) {
                    effectiveMethod = validated.edit.method
                    effectiveHeaders = validated.edit.headers
                    effectiveBody = Data(validated.edit.bodyText.utf8)
                    preview = effectiveBody
                    let reResolved = Self.resolveTargetURL(
                        target: validated.edit.urlString,
                        scheme: scheme,
                        fallbackHost: host,
                        fallbackPort: port
                    )
                    effectiveFullURL = reResolved.fullURL
                    effectiveHost = reResolved.host
                    effectivePort = reResolved.port
                    effectivePath = reResolved.path
                    effectiveQuery = reResolved.query
                    if let comps = URLComponents(string: effectiveFullURL), let sc = comps.scheme?.lowercased() {
                        effectiveScheme = sc
                    }
                    // 改写目标地址后重新复验自我回环防护
                    if localIPAddresses.contains(effectiveHost.lowercased()) && effectivePort == Int(boundPort) {
                        _ = await Self.sendRawHTTPResponse(
                            connection: connection,
                            statusCode: 400,
                            reason: "Bad Request",
                            contentType: "text/plain; charset=utf-8",
                            extraHeaders: [],
                            body: Data("断点改写目标指向本机代理端口，已拦截自我回环请求".utf8),
                            keepAlive: false
                        )
                        return false
                    }
                }
            }
        }

        // 3. 命中 Map Remote 域名/环境映射规则（若请求断点改写了地址，此处按改写后地址重评一次）
        var upstreamURLString = effectiveFullURL
        var overrideHostHeader: String? = nil
        var matchedMapRemoteRule: NetworkMapRemoteRule? = nil
        if let mapRule = mapRemoteRules.first(where: { $0.matches(method: effectiveMethod, host: effectiveHost, path: effectivePath) }),
           let rewritten = mapRule.rewriteURL(path: effectivePath, query: effectiveQuery) {
            upstreamURLString = rewritten.urlString
            overrideHostHeader = rewritten.hostHeader
            matchedMapRemoteRule = mapRule
        }

        // 4. 转发上游真实服务器
        guard let url = URL(string: upstreamURLString) else {
            _ = await Self.sendRawHTTPResponse(
                connection: connection,
                statusCode: 400,
                reason: "Bad Request",
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [],
                body: Data("无效代理请求地址".utf8),
                keepAlive: false
            )
            return false
        }

        let matchedResponseBreakpointRule: NetworkBreakpointRule? = (breakpointQueue?.isActivelyIntercepting == true)
            ? breakpointRules.first(where: { $0.matches(method: effectiveMethod, host: effectiveHost, path: effectivePath, isResponse: true) })
            : nil

        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        urlRequest.httpMethod = effectiveMethod
        for h in effectiveHeaders {
            let lower = h.key.lowercased()
            if lower == "proxy-connection"
                || lower == "connection"
                || lower == "keep-alive"
                || lower == "transfer-encoding"
                || lower == "content-length"
                || lower == "accept-encoding"
                || lower == "expect" {
                continue
            }
            if lower == "host", let overrideHostHeader {
                urlRequest.setValue(overrideHostHeader, forHTTPHeaderField: "Host")
                continue
            }
            urlRequest.addValue(h.value, forHTTPHeaderField: h.key)
        }
        if let overrideHostHeader, urlRequest.value(forHTTPHeaderField: "Host") == nil {
            urlRequest.setValue(overrideHostHeader, forHTTPHeaderField: "Host")
        }
        // 命中响应断点时显式要求上游不压缩，避免 URLSession 透明解压导致原始 Content-Encoding/Content-Length 失真
        if matchedResponseBreakpointRule != nil {
            urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        let pipe: UploadPipe?
        if let upload {
            guard effectiveMethod != "GET", effectiveMethod != "HEAD", let stream = UploadPipe() else { return false }
            pipe = stream
            urlRequest.httpBodyStream = stream.input
            if case .fixed(let size) = upload {
                urlRequest.setValue(String(size), forHTTPHeaderField: "Content-Length")
            }
            preview = Data()
            truncated = true
        } else {
            pipe = nil
            if !effectiveBody.isEmpty && effectiveMethod != "GET" && effectiveMethod != "HEAD" {
                urlRequest.httpBody = effectiveBody
            }
        }

        do {
            guard let pool = relayPool else {
                throw CancellationError()
            }
            urlRequest.timeoutInterval = 300
            let uploadTaskID = UUID()
            let uploadBox = UploadTaskBox()
            defer {
                uploadBox.markFinishedAndCancel()
                activeUploadTasks.removeValue(forKey: uploadTaskID)
            }
            let activeProfile = shouldApplyThrottling(toHost: effectiveHost) ? throttlingProfile : .disabled
            let mapTargetSummary = matchedMapRemoteRule?.targetSummary
            let bpQueueForResp = breakpointQueue
            let responseBreakpointEvaluator: (@Sendable (Int, [(key: String, value: String)], Data) async -> BreakpointResponseDecision)?
            if let bpQueueForResp, let respRule = matchedResponseBreakpointRule {
                let capMethod = effectiveMethod
                let capScheme = effectiveScheme
                let capHost = effectiveHost
                let capPort = effectivePort
                let capPath = effectivePath
                let capURL = effectiveFullURL
                responseBreakpointEvaluator = { statusCode, respHeaders, respBody in
                    await bpQueueForResp.awaitResponseDecision(
                        ruleID: respRule.id,
                        ruleName: respRule.name,
                        connectionID: connectionID,
                        method: capMethod,
                        scheme: capScheme,
                        host: capHost,
                        port: capPort,
                        path: capPath,
                        urlString: capURL,
                        statusCode: statusCode,
                        headers: respHeaders,
                        bodyText: String(data: respBody, encoding: .utf8) ?? ""
                    )
                }
            } else {
                responseBreakpointEvaluator = nil
            }
            let uploadBodySnapshot = effectiveBody
            let relay = try await pool.forward(
                request: urlRequest,
                connection: connection,
                keepAlive: keepAlive,
                headOnly: effectiveMethod == "HEAD",
                mapTarget: mapTargetSummary,
                throttlingProfile: activeProfile,
                responseBreakpointEvaluator: responseBreakpointEvaluator
            ) { [weak self] requestTask in
                if let upload, let pipe {
                    let task = Task {
                        await Self.transferUpload(connection, uploadBodySnapshot, upload, sink: pipe, upstream: requestTask)
                    }
                    if uploadBox.setIfActive(task) {
                        Task { await self?.registerUploadTask(task, id: uploadTaskID, box: uploadBox) }
                    } else {
                        task.cancel()
                    }
                }
            }
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            var keepAliveAfterUpload = keepAlive
            if let uploadProducer = uploadBox.task {
                if relay.status >= 400 {
                    uploadProducer.cancel()
                }
                if let received = await uploadProducer.value {
                    preview = received.preview
                    truncated = received.truncated
                    tail = received.tail
                } else if relay.status > 0 {
                    // 上游提前返回（如 401/413）且未消费完大上传体时，仍保留抓包记录并安全关闭 Keep-Alive
                    truncated = true
                    keepAliveAfterUpload = false
                } else {
                    return false
                }
            }
            let statusCode = relay.status
            let reason = Self.standardHTTPReasonPhrase(for: statusCode)
            let sentOK = relay.succeeded
            let effectiveKind: NetworkTrafficKind = matchedMapRemoteRule != nil
                ? .mappedRemote
                : (scheme == "https" ? .httpsDecrypted : .http)
            let entry = NetworkCaptureEntry(
                timestamp: start,
                method: head.method,
                scheme: scheme,
                host: host,
                port: port,
                path: path,
                query: query,
                statusCode: statusCode,
                statusReason: reason,
                durationMs: elapsed,
                requestHeaders: head.headers,
                requestBodyData: Data(preview.prefix(Self.maxCaptureBodyBytes)), requestBodyTruncated: truncated,
                responseHeaders: relay.headers,
                responseBodyData: relay.preview,
                responseBodyTruncated: !sentOK || relay.total > Int64(relay.preview.count),
                totalResponseBytes: relay.total,
                kind: effectiveKind,
                clientIP: clientIP,
                mappedRemoteRuleName: matchedMapRemoteRule?.name,
                mappedTargetURL: matchedMapRemoteRule != nil ? upstreamURLString : nil,
                wasBreakpointIntercepted: didInterceptRequestBreakpoint || relay.wasBreakpointIntercepted,
                wasThrottled: activeProfile != .disabled
            )
            onCapture?(entry)
            return keepAliveAfterUpload && sentOK
        } catch {
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            _ = await Self.sendRawHTTPResponse(
                connection: connection,
                statusCode: 502,
                reason: "Bad Gateway",
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [],
                body: Data("上游服务器连接失败：\(error.localizedDescription)".utf8),
                keepAlive: false
            )
            let entry = NetworkCaptureEntry(
                timestamp: start,
                method: head.method,
                scheme: scheme,
                host: host,
                port: port,
                path: path,
                query: query,
                statusCode: 502,
                statusReason: "Bad Gateway",
                durationMs: elapsed,
                requestHeaders: head.headers,
                requestBodyData: Data(preview.prefix(Self.maxCaptureBodyBytes)), requestBodyTruncated: truncated,
                kind: matchedMapRemoteRule != nil ? .mappedRemote : (scheme == "https" ? .httpsDecrypted : .http),
                clientIP: clientIP,
                mappedRemoteRuleName: matchedMapRemoteRule?.name,
                mappedTargetURL: matchedMapRemoteRule != nil ? upstreamURLString : nil,
                wasBreakpointIntercepted: didInterceptRequestBreakpoint,
                wasThrottled: shouldApplyThrottling(toHost: effectiveHost) && throttlingProfile != .disabled,
                errorMessage: error.localizedDescription
            )
            onCapture?(entry)
            return false
        }
    }

    // MARK: - WebSocket (101 Switching Protocols) 全双工透明升级透传

    private func handleWebSocketUpgrade(
        clientConn: NWConnection,
        prefetched: Data,
        head: ParsedHTTPRequestHead,
        host: String,
        port: Int,
        path: String,
        query: String,
        useTLSUpstream: Bool,
        clientIP: String
    ) async {
        let start = Date()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let params: NWParameters = useTLSUpstream ? .tls : .tcp
        let upstream = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        guard await Self.waitForReady(connection: upstream, queue: queue, timeoutSeconds: 10) else {
            upstream.cancel()
            await Self.sendRawHTTPResponse(
                connection: clientConn,
                statusCode: 502,
                reason: "Bad Gateway",
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [],
                body: Data("WebSocket 上游连接失败：\(host):\(port)".utf8),
                keepAlive: false
            )
            return
        }

        // 组装并原样转发 HTTP Upgrade 握手请求
        let reqTarget = query.isEmpty ? path : "\(path)?\(query)"
        var rawUpgrade = "\(head.method) \(reqTarget) HTTP/1.1\r\n"
        var hasHost = false
        for h in head.headers {
            if h.key.caseInsensitiveCompare("Proxy-Connection") == .orderedSame { continue }
            if h.key.caseInsensitiveCompare("Host") == .orderedSame { hasHost = true }
            rawUpgrade += "\(h.key): \(h.value)\r\n"
        }
        if !hasHost {
            rawUpgrade += "Host: \(host)\r\n"
        }
        rawUpgrade += "\r\n"

        guard await Self.sendData(Data(rawUpgrade.utf8), on: upstream) else {
            upstream.cancel()
            return
        }

        let downBytes = ByteCounterBox(limit: 65536)
        let upBytes = ByteCounterBox(limit: 65536)
        if !prefetched.isEmpty {
            guard await Self.sendData(prefetched, on: upstream) else { upstream.cancel(); return }
            upBytes.record(prefetched)
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.pipeBytes(from: clientConn, to: upstream, counter: upBytes)
            }
            group.addTask {
                await Self.pipeBytes(from: upstream, to: clientConn, counter: downBytes)
            }
            await group.next()
            upstream.cancel()
            clientConn.cancel()
            group.cancelAll()
        }

        let response = downBytes.prefix
        let boundary = response.range(of: Data("\r\n\r\n".utf8))
        let status = boundary.flatMap { range in
            String(decoding: response[..<range.lowerBound].prefix(128), as: UTF8.self)
                .split(separator: " ").dropFirst().first.flatMap { Int($0) }
        }
        var entry = NetworkCaptureEntry(
            timestamp: start,
            method: "WS",
            scheme: useTLSUpstream ? "wss" : "ws",
            host: host,
            port: port,
            path: path,
            query: query,
            statusCode: status,
            statusReason: status == 101 ? "Switching Protocols" : "升级未完成",
            durationMs: Int(Date().timeIntervalSince(start) * 1000),
            requestHeaders: head.headers,
            responseHeaders: [("X-WS-Upstream-Bytes", "\(upBytes.value)"), ("X-WS-Downstream-Bytes", "\(downBytes.value)")],
            totalResponseBytes: downBytes.value + upBytes.value,
            kind: .websocket,
            clientIP: clientIP
        )
        if status == 101, let boundary {
            entry.sentFrames = WebSocketPreview.frames(upBytes.prefix, upstream: true)
            entry.receivedFrames = WebSocketPreview.frames(response[boundary.upperBound...], upstream: false)
        }
        onCapture?(entry)
    }

    // MARK: - HTTPS CONNECT（双模式：透明直连透传 / 本地开发证书解码）

    private func handleConnectTunnel(
        connection: NWConnection,
        connectionID: UUID = UUID(),
        head: ParsedHTTPRequestHead,
        clientIP: String
    ) async {
        let parsed = Self.parseHostPort(head.target, defaultPort: 443)
        let host = parsed.host
        let port = parsed.port
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            return
        }
        // 拦截 CONNECT 指向本机代理监听端口的自我回环请求
        if localIPAddresses.contains(host.lowercased()) && port == Int(boundPort) {
            _ = await Self.sendData(Data("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n".utf8), on: connection)
            return
        }

        let bypass = Self.shouldBypassDecryption(
            host: host,
            decryptHTTPS: decryptHTTPS,
            userBypassDomains: userBypassDomains,
            decryptionHosts: decryptionHosts
        )

        if bypass {
            // 直连模式：先回复 200 Connection Established，再透明转发原始 TCP 字节流
            let established = Data("HTTP/1.1 200 Connection Established\r\nProxy-Agent: IPA-Builder/1.5\r\n\r\n".utf8)
            guard await Self.sendData(established, on: connection) else { return }
            await runTransparentTCPTunnel(
                clientConn: connection,
                host: host,
                port: port,
                nwPort: nwPort,
                clientIP: clientIP
            )
            return
        }

        // HTTPS 解码模式：先就绪域名证书与本机 TLS 服务端，再回复 200 Connection Established，
        // 彻底杜绝 40+ 域名并发冷启动时客户端收到 200 后长时间等不到 ServerHello 导致的握手超时！
        let start = Date()
        do {
            let identity = try await caManager.identity(forHost: host)
            await runTLSInterceptedHTTPS(
                clientConn: connection,
                connectionID: connectionID,
                host: host,
                port: port,
                identity: identity,
                clientIP: clientIP,
                startedAt: start
            )
        } catch {
            let errResp = Data("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n".utf8)
            _ = await Self.sendData(errResp, on: connection)
            let entry = NetworkCaptureEntry(
                timestamp: start,
                method: "CONNECT",
                scheme: "https",
                host: host,
                port: port,
                path: "/",
                durationMs: Int(Date().timeIntervalSince(start) * 1000),
                kind: .localCertificateFailure,
                clientIP: clientIP,
                errorMessage: "无法签发本地联调证书：\(error.localizedDescription)"
            )
            onCapture?(entry)
        }
    }

    private func runTransparentTCPTunnel(
        clientConn: NWConnection,
        host: String,
        port: Int,
        nwPort: NWEndpoint.Port,
        clientIP: String
    ) async {
        let start = Date()
        let upstream = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let connected = await Self.waitForReady(connection: upstream, queue: queue, timeoutSeconds: 10)
        guard connected else {
            upstream.cancel()
            let entry = NetworkCaptureEntry(
                timestamp: start,
                method: "CONNECT",
                scheme: "https",
                host: host,
                port: port,
                path: "/",
                durationMs: Int(Date().timeIntervalSince(start) * 1000),
                kind: .httpsTunnel,
                clientIP: clientIP,
                errorMessage: "无法连接目标服务器 \(host):\(port)"
            )
            onCapture?(entry)
            return
        }

        let downBytes = ByteCounterBox()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.pipeBytes(from: clientConn, to: upstream, counter: nil)
            }
            group.addTask {
                await Self.pipeBytes(from: upstream, to: clientConn, counter: downBytes)
            }
            await group.next()
            upstream.cancel()
            clientConn.cancel()
            group.cancelAll()
        }

        let entry = NetworkCaptureEntry(
            timestamp: start,
            method: "CONNECT",
            scheme: "https",
            host: host,
            port: port,
            path: "/",
            statusCode: 200,
            statusReason: "直连透传",
            durationMs: Int(Date().timeIntervalSince(start) * 1000),
            totalResponseBytes: downBytes.value,
            kind: .httpsTunnel,
            clientIP: clientIP
        )
        onCapture?(entry)
    }

    /// 使用本机环回 NWProtocolTLS 服务端承接客户端 TLS 握手，将明文 HTTP 请求交由代理与 Mock 引擎处理
    private func runTLSInterceptedHTTPS(
        clientConn: NWConnection,
        connectionID: UUID = UUID(),
        host: String,
        port: Int,
        identity: SecIdentity,
        clientIP: String,
        startedAt: Date
    ) async {
        guard let secIdentity = sec_identity_create(identity) else { return }
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tlsOptions.securityProtocolOptions, "http/1.1")

        let params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let loopbackListener = try? NWListener(using: params) else { return }

        let acceptedTLSBox = ConnectionWaiterBox()
        let loopbackPort: UInt16? = await withCheckedContinuation { continuation in
            let settled = StateBox(false)
            loopbackListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.claim() {
                        continuation.resume(returning: loopbackListener.port?.rawValue)
                    }
                case .failed, .cancelled:
                    if settled.claim() {
                        continuation.resume(returning: nil)
                    }
                default:
                    break
                }
            }
            loopbackListener.newConnectionHandler = { tlsConn in
                acceptedTLSBox.fulfill(tlsConn)
            }
            loopbackListener.start(queue: self.queue)
        }

        defer { loopbackListener.cancel() }
        guard let localPort = loopbackPort,
              let nwLocalPort = NWEndpoint.Port(rawValue: localPort) else { return }

        // 1. 先连好本机环回桥接并接管 decryptedConn，确保 BoringSSL TLS 服务端处于热就绪状态
        let bridgeToTLS = NWConnection(host: .ipv4(.loopback), port: nwLocalPort, using: .tcp)
        guard await Self.waitForReady(connection: bridgeToTLS, queue: queue, timeoutSeconds: 5) else {
            bridgeToTLS.cancel()
            return
        }
        defer { bridgeToTLS.cancel() }

        guard let decryptedConn = await acceptedTLSBox.wait(timeoutSeconds: 5) else {
            return
        }

        // 2. 启动 decryptedConn 等待握手，并立即向 iPhone 回复 200 Connection Established 再开始双向桥接
        let tlsWaitTask = Task {
            await Self.waitForReadyWithReason(connection: decryptedConn, queue: self.queue, timeoutSeconds: 8, failOnWaiting: true)
        }
        let established = Data("HTTP/1.1 200 Connection Established\r\nProxy-Agent: IPA-Builder/1.5\r\n\r\n".utf8)
        guard await Self.sendData(established, on: clientConn) else {
            decryptedConn.cancel()
            tlsWaitTask.cancel()
            return
        }

        let clientToBridgeTask = Task {
            await Self.pipeBytes(from: clientConn, to: bridgeToTLS, counter: nil)
            // 关键：当真机在 TLS 握手期间或握手后主动关闭 TCP（未信任证书或 SSL Pinning）时，
            // 立即向 bridgeToTLS 发送 FIN/EOF，避免 decryptedConn 挂起超时或泄漏端口！
            await Self.sendEOF(on: bridgeToTLS)
        }
        let bridgeToClientTask = Task {
            await Self.pipeBytes(from: bridgeToTLS, to: clientConn, counter: nil)
        }
        defer {
            clientToBridgeTask.cancel()
            bridgeToClientTask.cancel()
        }

        // TLS 1.3 的证书拒绝告警也可能在首次读取时才到达。
        let firstRead = TLSReadStatus()
        let tlsResult = await tlsWaitTask.value
        guard tlsResult.ready else {
            decryptedConn.cancel()
            guard !Task.isCancelled, tlsResult.failureReason != nil else { return }
            let reasonSuffix = tlsResult.failureReason.map { "（底层原因：\($0)）" } ?? ""
            let entry = NetworkCaptureEntry(
                timestamp: startedAt,
                method: "HTTPS",
                scheme: "https",
                host: host,
                port: port,
                path: "/",
                durationMs: Int(Date().timeIntervalSince(startedAt) * 1000),
                kind: tlsResult.kind,
                clientIP: clientIP,
                errorMessage: "\(tlsResult.kind.badgeText)\(reasonSuffix)"
            )
            onCapture?(entry)
            return
        }

        // HTTP/1.1 Keep-Alive 持久 TLS 会话复用：同一条已握手 TLS 连接上连续处理多条请求（大幅降低真机请求延迟！）
        var handledCount = 0
        var tlsReadBuffer = Data()
        while handledCount < 100 && !Task.isCancelled {
            let timeout: Double = handledCount == 0 ? 12 : 25
            guard let decryptedRequest = await Self.readHTTPRequest(from: decryptedConn, buffer: &tlsReadBuffer, headTimeoutSeconds: timeout, status: firstRead) else {
                break
            }
            handledCount += 1

            if Self.isWebSocketUpgrade(head: decryptedRequest.head) {
                guard decryptedRequest.upload == nil else { break }
                let resolved = Self.resolveTargetURL(
                    target: decryptedRequest.head.target,
                    scheme: "https",
                    fallbackHost: host,
                    fallbackPort: port
                )
                await handleWebSocketUpgrade(
                    clientConn: decryptedConn,
                    prefetched: tlsReadBuffer,
                    head: decryptedRequest.head,
                    host: resolved.host,
                    port: resolved.port,
                    path: resolved.path,
                    query: resolved.query,
                    useTLSUpstream: true,
                    clientIP: clientIP
                )
                break
            }

            let keepAlive = Self.shouldKeepAlive(head: decryptedRequest.head)
            let canContinue = await handlePlainHTTPProxy(
                connection: decryptedConn,
                connectionID: connectionID,
                head: decryptedRequest.head,
                body: decryptedRequest.body, upload: decryptedRequest.upload, tail: &tlsReadBuffer,
                scheme: "https",
                defaultHost: host,
                defaultPort: port,
                clientIP: clientIP,
                keepAlive: keepAlive
            )
            if !keepAlive || !canContinue { break }
        }

        if handledCount > 0 {
            // 发送 TLS close_notify / EOF，等待 bridgeToClientTask 把最后密文完整刷给 iPhone（上限 3 秒）
            await Self.sendEOF(on: decryptedConn)
            await withTaskGroup(of: Void.self) { drainGroup in
                drainGroup.addTask { await bridgeToClientTask.value }
                drainGroup.addTask { try? await Task.sleep(for: .seconds(3)) }
                await drainGroup.next()
                drainGroup.cancelAll()
            }
            decryptedConn.cancel()
        } else {
            decryptedConn.cancel()
            guard !Task.isCancelled,
                  let kind = Self.firstRequestFailure(error: firstRead.error, receivedBytes: firstRead.receivedBytes) else { return }
            let entry = NetworkCaptureEntry(
                method: "HTTPS", scheme: "https", host: host, port: port, path: "/",
                durationMs: Int(Date().timeIntervalSince(startedAt) * 1000),
                kind: kind, clientIP: clientIP,
                errorMessage: kind == .tlsCertificateRejected
                    ? "客户端拒绝了联调证书，请检查该设备的证书信任设置。"
                    : "连接已结束，未收到完整的 HTTP 请求。"
            )
            onCapture?(entry)
        }
    }

    private func registerUploadTask(_ task: Task<UploadResult?, Never>, id: UUID, box: UploadTaskBox) {
        guard !box.isFinished else {
            task.cancel()
            return
        }
        activeUploadTasks[id] = task
    }

    private nonisolated final class UploadTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Task<UploadResult?, Never>?
        private var finished = false
        var task: Task<UploadResult?, Never>? { lock.withLock { stored } }
        var isFinished: Bool { lock.withLock { finished } }
        func setIfActive(_ t: Task<UploadResult?, Never>) -> Bool {
            lock.withLock {
                guard !finished else { return false }
                stored = t
                return true
            }
        }
        func markFinishedAndCancel() {
            let t: Task<UploadResult?, Never>? = lock.withLock {
                finished = true
                return stored
            }
            t?.cancel()
        }
    }

    // MARK: - 安全请求重放（Replay：限量 N+1 流式读取 + 总截止时间 + 取消支持）

    static func replay(
        entry: NetworkCaptureEntry,
        maxBodyBytes: Int = maxCaptureBodyBytes,
        timeoutSeconds: TimeInterval = 25
    ) async -> NetworkCaptureEntry {
        let start = Date()
        guard !entry.requestBodyTruncated, let url = URL(string: entry.fullURL) else {
            var failed = entry
            failed.id = UUID()
            failed.timestamp = start
            failed.kind = .replayed
            failed.errorMessage = entry.requestBodyTruncated ? "请求体不完整，无法重发" : "重放地址无效"
            return failed
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        req.httpMethod = entry.method
        for h in entry.requestHeaders {
            let lower = h.key.lowercased()
            if lower == "content-length"
                || lower == "accept-encoding"
                || lower == "connection"
                || lower == "proxy-connection"
                || lower == "transfer-encoding"
                || lower == "keep-alive"
                || lower == "expect" {
                continue
            }
            req.addValue(h.value, forHTTPHeaderField: h.key)
        }
        if !entry.requestBodyData.isEmpty && entry.method != "GET" && entry.method != "HEAD" {
            req.httpBody = entry.requestBodyData
        }

        do {
            let resp = try await BoundedReplayExecutor.execute(
                request: req,
                maxBodyBytes: maxBodyBytes,
                timeoutSeconds: timeoutSeconds
            )
            let reason = Self.standardHTTPReasonPhrase(for: resp.statusCode)
            return NetworkCaptureEntry(
                timestamp: start,
                method: entry.method,
                scheme: entry.scheme,
                host: entry.host,
                port: entry.port,
                path: entry.path,
                query: entry.query,
                statusCode: resp.statusCode,
                statusReason: reason,
                durationMs: Int(Date().timeIntervalSince(start) * 1000),
                requestHeaders: entry.requestHeaders,
                requestBodyData: entry.requestBodyData,
                responseHeaders: resp.headers,
                responseBodyData: resp.bodyData,
                responseBodyTruncated: resp.truncated,
                totalResponseBytes: resp.totalBytes,
                kind: .replayed,
                clientIP: "Mac Replay"
            )
        } catch {
            return NetworkCaptureEntry(
                timestamp: start,
                method: entry.method,
                scheme: entry.scheme,
                host: entry.host,
                port: entry.port,
                path: entry.path,
                query: entry.query,
                statusCode: 502,
                statusReason: "Replay Failed",
                durationMs: Int(Date().timeIntervalSince(start) * 1000),
                requestHeaders: entry.requestHeaders,
                requestBodyData: entry.requestBodyData,
                kind: .replayed,
                clientIP: "Mac Replay",
                errorMessage: error.localizedDescription
            )
        }
    }

    // MARK: - Low-level Network Helpers

    private static func resolveTargetURL(
        target: String,
        scheme: String,
        fallbackHost: String,
        fallbackPort: Int
    ) -> (fullURL: String, host: String, port: Int, path: String, query: String) {
        if let comps = URLComponents(string: target), let h = comps.host, !h.isEmpty {
            let sc = comps.scheme ?? scheme
            let pt = comps.port ?? (sc == "https" ? 443 : 80)
            let p = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
            let q = comps.percentEncodedQuery ?? ""
            return (target, h, pt, p, q)
        }
        let parsed = parseHostPort(fallbackHost, defaultPort: fallbackPort)
        let host = parsed.host.isEmpty ? "localhost" : parsed.host
        let port = parsed.port
        let pathAndQuery = target.hasPrefix("/") ? target : "/\(target)"
        let splitQ = pathAndQuery.split(separator: "?", maxSplits: 1)
        let path = String(splitQ.first ?? "/")
        let query = splitQ.count > 1 ? String(splitQ[1]) : ""
        let defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        let hostForURL = host.contains(":") ? "[\(host)]" : host
        let authority = defaultPort ? hostForURL : "\(hostForURL):\(port)"
        let full = query.isEmpty ? "\(scheme)://\(authority)\(path)" : "\(scheme)://\(authority)\(path)?\(query)"
        return (full, host, port, path, query)
    }

    /// 仅由读取请求的任务写入，回调写入使用锁保护。
    private final class TLSReadStatus: @unchecked Sendable {
        private let lock = NSLock()
        private var failure: NWError?
        var error: NWError? { lock.withLock { failure } }
        func record(_ error: NWError?) { lock.withLock { failure = error } }
        var receivedBytes = false
    }

    /// - Parameters:
    ///   - error: 首次读取时收到的网络错误。
    ///   - receivedBytes: 是否已经读取部分 HTTP 报文。
    /// - Returns: 只有明确的拒绝信号或残缺报文才产生错误记录。
    static func firstRequestFailure(error: NWError?, receivedBytes: Bool) -> NetworkTrafficKind? {
        if case .tls(let code) = error,
           [errSSLPeerUnknownCA, errSSLPeerBadCert, errSSLPeerCertUnknown, errSSLPeerCertExpired, errSSLPeerCertRevoked].contains(code) {
            return .tlsCertificateRejected
        }
        return receivedBytes ? .incompleteRequest : nil
    }

    private enum UploadFraming: Sendable {
        case fixed(Int)
        case chunked
    }

    /// 仅保留有界预览和下一条请求的残余字节。
    private struct UploadResult: Sendable {
        var preview = Data()
        var truncated = false
        var tail = Data()
    }

    /// 两个端点分别由 URLSession 和唯一的生产任务持有，避免大文件落盘。
    private nonisolated final class UploadPipe: @unchecked Sendable {
        let input: InputStream
        let output: OutputStream
        init?() {
            var reader: InputStream?
            var writer: OutputStream?
            Stream.getBoundStreams(withBufferSize: 262144, inputStream: &reader, outputStream: &writer)
            guard let reader, let writer else { return nil }
            input = reader
            output = writer
        }

        func send(_ data: Data) async -> Bool {
            var offset = 0
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while offset < data.count {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
                if !output.hasSpaceAvailable {
                    guard output.streamStatus == .open || output.streamStatus == .opening else { return false }
                    do { try await Task.sleep(for: .milliseconds(2)) } catch { return false }
                    continue
                }
                let written = data.withUnsafeBytes { bytes -> Int in
                    guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return output.write(base.advanced(by: offset), maxLength: data.count - offset)
                }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    /// - Parameters:
    ///   - connection: 客户端连接。
    ///   - initial: 读取头部时已经收到的正文。
    ///   - framing: 长度或分块边界。
    ///   - sink: 上游写入端，命中本地规则时只消费报文。
    ///   - upstream: 异常结束时须先取消上游，防止把半包当作正常的流结束。
    /// - Returns: 完整消费后返回预览和下一条请求，异常或取消时返回空值。
    private static func transferUpload(_ connection: NWConnection, _ initial: Data, _ framing: UploadFraming,
                                       sink: UploadPipe?, upstream: URLSessionTask? = nil) async -> UploadResult? {
        var complete = false
        sink?.output.open()
        defer {
            if !complete { upstream?.cancel() }
            sink?.output.close()
        }
        var result = UploadResult()
        var pending = initial
        func fill() async -> Bool {
            guard !Task.isCancelled,
                  let more = await receiveChunk(from: connection, maxLength: 65536, timeoutSeconds: 15),
                  !more.isEmpty else { return false }
            pending.append(more)
            return true
        }
        func line() async -> Data? {
            let delimiter = Data([13, 10])
            while true {
                if let boundary = pending.range(of: delimiter) {
                    let value = Data(pending[..<boundary.lowerBound])
                    guard value.count <= 8192 else { return nil }
                    pending.removeSubrange(..<boundary.upperBound)
                    return value
                }
                guard pending.count <= 8192, await fill() else { return nil }
            }
        }
        func consume(_ size: Int) async -> Bool {
            var left = size
            while left > 0 {
                if pending.isEmpty { guard await fill() else { return false } }
                let count = min(pending.count, left)
                let part = Data(pending.prefix(count))
                if let sink, !(await sink.send(part)) { return false }
                let room = maxCaptureBodyBytes - result.preview.count
                result.preview.append(part.prefix(room))
                if count > room { result.truncated = true }
                pending.removeFirst(count)
                left -= count
            }
            return true
        }
        switch framing {
        case .fixed(let count):
            guard await consume(count) else { return nil }
        case .chunked:
            while true {
                guard let header = await line() else { return nil }
                let digits = header.prefix { $0 != 59 }
                guard !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                      let size = Int(String(decoding: digits, as: UTF8.self), radix: 16) else { return nil }
                if size == 0 { break }
                guard await consume(size), let end = await line(), end.isEmpty else { return nil }
            }
            var remaining = 65536
            while true {
                guard let trailer = await line() else { return nil }
                if trailer.isEmpty { break }
                remaining -= trailer.count + 2
                guard remaining >= 0, trailer.contains(58) else { return nil }
            }
        }
        complete = true
        result.tail = Data(pending)
        return result
    }

    private static func readHTTPRequest(
        from connection: NWConnection,
        buffer: inout Data,
        headTimeoutSeconds: Double = 12, status: TLSReadStatus? = nil
    ) async -> (head: ParsedHTTPRequestHead, body: Data, upload: UploadFraming?)? {
        var parsedHead: ParsedHTTPRequestHead? = buffer.isEmpty ? nil : parseHTTPRequestHead(buffer)

        while parsedHead == nil {
            guard buffer.count < 128 * 1024 else { return nil }
            guard let chunk = await receiveChunk(from: connection, maxLength: 16384, timeoutSeconds: headTimeoutSeconds, status: status), !chunk.isEmpty else {
                return nil
            }
            buffer.append(chunk)
            status?.receivedBytes = true
            parsedHead = parseHTTPRequestHead(buffer)
        }

        guard let head = parsedHead else { return nil }
        var body = Data(buffer[head.bodyStartIndex...])
        buffer.removeAll(keepingCapacity: true)
        let encodings = head.headers.filter { $0.key.lowercased() == "transfer-encoding" }
        let lengths = head.headers.filter { $0.key.lowercased() == "content-length" }
        guard encodings.count <= 1, lengths.count <= 1 else { return nil }
        let length = lengths.first?.value ?? "0"
        guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(length) else { return nil }
        if let encoding = encodings.first {
            guard encoding.value.lowercased() == "chunked", lengths.isEmpty else { return nil }
        }
        if head.headerValue("Expect")?.lowercased().contains("100-continue") == true {
            guard await sendData(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), on: connection) else { return nil }
        }
        if !encodings.isEmpty {
            var parser = ChunkReader()
            switch parser.consume(body) {
            case .invalid: return nil
            case .complete:
                buffer = Data(body[parser.cursor...])
                return (head, parser.decoded, nil)
            case .pending:
                return (head, body, .chunked)
            }
        }
        if count > maxCaptureBodyBytes { return (head, body, .fixed(count)) }
        while body.count < count {
            guard let chunk = await receiveChunk(from: connection, maxLength: min(65536, count - body.count), timeoutSeconds: 15),
                  !chunk.isEmpty else { return nil }
            body.append(chunk)
        }
        buffer = Data(body.dropFirst(count))
        return (head, Data(body.prefix(count)), nil)
    }

    /// 在累计缓冲区上逐块推进，零块后必须完整消费尾部字段及空行。
    nonisolated struct ChunkReader: Sendable {
        enum State { case pending, invalid, complete }
        private(set) var cursor = 0
        private(set) var decoded = Data()
        private var trailers = false
        private var size: Int?
        mutating func consume(_ raw: Data) -> State {
            let crlf = Data([13, 10])
            while cursor < raw.endIndex {
                if let size {
                    guard raw.endIndex - cursor >= size + 2 else { return .pending }
                    let end = cursor + size
                    guard raw[end] == 13, raw[end + 1] == 10 else { return .invalid }
                    decoded.append(raw[cursor..<end])
                    cursor = end + 2
                    self.size = nil
                    continue
                }
                guard let end = raw.range(of: crlf, in: cursor..<raw.endIndex) else {
                    return raw.endIndex - cursor > 8192 ? .invalid : .pending
                }
                let line = raw[cursor..<end.lowerBound]
                guard line.count <= 8192 else { return .invalid }
                cursor = end.upperBound
                if trailers {
                    if line.isEmpty { return .complete }
                    guard line.contains(58) else { return .invalid }
                    continue
                }
                let digits = line.prefix { $0 != 59 }
                guard !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                      let value = Int(String(decoding: digits, as: UTF8.self), radix: 16),
                      value <= Int.max - 2 else { return .invalid }
                if value == 0 { trailers = true } else { size = value }
            }
            return .pending
        }
    }

    static func decodeChunkedBody(_ raw: Data) -> (decoded: Data, complete: Bool) {
        var reader = ChunkReader()
        let state = reader.consume(Data(raw))
        return (reader.decoded, state == .complete)
    }

    private static func receiveChunk(from connection: NWConnection, maxLength: Int, timeoutSeconds: Double? = nil, status: TLSReadStatus? = nil) async -> Data? {
        await withCheckedContinuation { continuation in
            let settled = StateBox(false)
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { content, _, isComplete, error in
                guard settled.claim() else { return }
                status?.record(error)
                if let content, !content.isEmpty {
                    continuation.resume(returning: content)
                } else if isComplete || error != nil {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: nil)
                }
            }
            if let timeoutSeconds {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                    if settled.claim() {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    private static func sendData(_ data: Data, on connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static func sendEOF(on connection: NWConnection) async {
        await withCheckedContinuation { continuation in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                continuation.resume()
            })
        }
    }

    @discardableResult
    private static func sendRawHTTPResponse(
        connection: NWConnection,
        statusCode: Int,
        reason: String,
        contentType: String,
        extraHeaders: [(String, String)],
        body: Data,
        isHeadRequest: Bool = false,
        keepAlive: Bool = false
    ) async -> Bool {
        let suppressBody = isHeadRequest || statusCode == 204 || statusCode == 304 || (100..<200).contains(statusCode)
        let effectiveBody = suppressBody ? Data() : body
        var head = "HTTP/1.1 \(statusCode) \(reason)\r\n"
        if !suppressBody {
            head += "Content-Type: \(contentType)\r\n"
            head += "Content-Length: \(effectiveBody.count)\r\n"
        } else if isHeadRequest {
            head += "Content-Type: \(contentType)\r\n"
            head += "Content-Length: \(body.count)\r\n"
        }
        head += keepAlive ? "Connection: keep-alive\r\nKeep-Alive: timeout=25, max=100\r\n" : "Connection: close\r\n"
        for (k, v) in extraHeaders {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(effectiveBody)
        return await sendData(payload, on: connection)
    }

    private static func waitForReady(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutSeconds: Double,
        failOnWaiting: Bool = false
    ) async -> Bool {
        await waitForReadyWithReason(
            connection: connection,
            queue: queue,
            timeoutSeconds: timeoutSeconds,
            failOnWaiting: failOnWaiting
        ).ready
    }

    private static func waitForReadyWithReason(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutSeconds: Double,
        failOnWaiting: Bool = false
    ) async -> (ready: Bool, failureReason: String?, kind: NetworkTrafficKind) {
        await withCheckedContinuation { continuation in
            let settled = StateBox(false)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.claim() { continuation.resume(returning: (true, nil, .httpsDecrypted)) }
                case .waiting(let err):
                    if failOnWaiting, settled.claim() {
                        continuation.resume(returning: (false, err.localizedDescription, Self.firstRequestFailure(error: err, receivedBytes: false) ?? .tlsHandshakeFailure))
                    }
                case .failed(let err):
                    if settled.claim() {
                        continuation.resume(returning: (false, err.localizedDescription, Self.firstRequestFailure(error: err, receivedBytes: false) ?? .tlsHandshakeFailure))
                    }
                case .cancelled:
                    if settled.claim() {
                        continuation.resume(returning: (false, nil, .tlsHandshakeFailure))
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if settled.claim() {
                    continuation.resume(returning: (false, "TLS 握手超时（\(Int(timeoutSeconds))s）", .tlsTimeout))
                }
            }
        }
    }

    private static func pipeBytes(from source: NWConnection, to destination: NWConnection, counter: ByteCounterBox?) async {
        while !Task.isCancelled {
            guard let chunk = await receiveChunk(from: source, maxLength: 65536), !chunk.isEmpty else {
                break
            }
            counter?.record(chunk)
            let ok = await sendData(chunk, on: destination)
            if !ok { break }
        }
    }

    private final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ initial: Bool) { value = initial }
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if value { return false }
            value = true
            return true
        }
    }

    private final class ByteCounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var total: Int64 = 0
        private let limit: Int
        private var sample = Data()
        init(limit: Int = 0) { self.limit = limit }
        func record(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            total += Int64(chunk.count)
            if sample.count < limit { sample.append(chunk.prefix(limit - sample.count)) }
        }
        var prefix: Data {
            lock.lock()
            defer { lock.unlock() }
            return sample
        }
        func add(_ n: Int64) {
            lock.lock()
            total += n
            lock.unlock()
        }
        var value: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return total
        }
    }

    private final class ConnectionWaiterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var connection: NWConnection?
        private var continuation: CheckedContinuation<NWConnection?, Never>?
        private var finished = false

        func fulfill(_ conn: NWConnection) {
            lock.lock()
            if finished {
                lock.unlock()
                conn.cancel()
                return
            }
            finished = true
            if let cont = continuation {
                continuation = nil
                lock.unlock()
                cont.resume(returning: conn)
            } else {
                connection = conn
                lock.unlock()
            }
        }

        func wait(timeoutSeconds: Double) async -> NWConnection? {
            await withCheckedContinuation { cont in
                lock.lock()
                if let conn = connection {
                    connection = nil
                    lock.unlock()
                    cont.resume(returning: conn)
                    return
                }
                if finished {
                    lock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                continuation = cont
                lock.unlock()

                DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    if !self.finished, let c = self.continuation {
                        self.finished = true
                        self.continuation = nil
                        self.lock.unlock()
                        c.resume(returning: nil)
                    } else {
                        self.lock.unlock()
                    }
                }
            }
        }
    }
}
