import Foundation
import Observation
import zlib

/// 真机 App 网络抓包与联调状态仓库（纯内存 2,000 条环形上限，60ms 批量合帧）
@Observable
final class NetworkCaptureStore {
    static let maxEntries = 2000
    /// 内存安全预算：所有已捕获请求与响应正文总量不超过 64 MB，超出时自动释放最旧记录正文（保留状态与请求头元数据）
    static let maxTotalPayloadBytes = 64 * 1024 * 1024

    var isRunning: Bool = false
    var isStarting: Bool = false
    var preferredPort: UInt16 = 8888
    var listenPort: UInt16 = 8888
    var decryptHTTPS: Bool = true
    var availableInterfaces: [LANInterfaceOption] = []
    var selectedInterfaceID: String = ""
    var lastError: String? = nil

    /// 抓包瀑布流列表（纯内存，严禁静默落盘）
    var entries: [NetworkCaptureEntry] = []
    var selectedEntryID: UUID? = nil
    var focusFilter: NetworkFocusFilter = .all
    var contentTypeFilter: NetworkContentTypeFilter = .all
    var statusFilter: NetworkStatusFilter = .all
    var selectedHostFilter: String? = nil
    var selectedPathPrefixFilter: String? = nil
    var methodFilter: String = "ALL"
    var searchQuery: String = ""
    var sortColumn: NetworkSortColumn = .time
    var sortDirection: NetworkSortDirection = .ascending
    var maskSensitiveHeaders: Bool = true
    /// 暂停记录（保持代理透明转发不断网，但冻结瀑布流列表方便从容排查）
    var isCapturePaused: Bool = false
    /// 新请求到达时自动滚动到列表底部
    var autoScrollToLatest: Bool = false
    /// Mac 本机与 Xcode iOS 模拟器系统代理托管状态
    var systemProxyEnabled: Bool = false
    var isTogglingSystemProxy: Bool = false
    /// 弱网与延迟限速档位
    var throttlingProfile: NetworkThrottlingProfile = .disabled
    var throttlingScopedToPinnedDomains: Bool = false
    /// 收藏标星条目 ID（清空列表时可选择保留收藏）
    var starredIDs: Set<UUID> = []
    /// 请求对比基准条目 ID
    var diffBaselineEntryID: UUID? = nil

    /// 实时连接遥测：精确区分「未连上代理」vs「已下载证书」vs「未开启信任」vs「已成功解密 HTTPS」
    var totalAcceptedConnections: Int = 0
    var connectedClientIPs: [String] = []
    var hasServedCertDownload: Bool = false
    var tlsHandshakeFailureCount: Int = 0
    var hasDecryptedAnyHTTPS: Bool = false
    var rootCertFilePath: String? = nil

    /// 收到首条真实请求后自动折叠引导卡片
    var hasReceivedFirstTraffic: Bool = false
    /// 停止抓包后提示测试人员记得还原 iPhone Wi-Fi 代理
    var showStopWiFiReminder: Bool = false
    /// 统计计数
    var totalCapturedCount: Int = 0
    var mockedHitCount: Int = 0
    var mappedRemoteHitCount: Int = 0
    var errorHitCount: Int = 0
    var mockRuleHitCounts: [String: Int] = [:]
    var mapRemoteRuleHitCounts: [String: Int] = [:]
    var isReplaying: Bool = false

    @ObservationIgnored private let caManager: LocalDevCAManager
    @ObservationIgnored private let systemProxyManager: SystemProxyManager
    @ObservationIgnored private var proxyServer: NetworkProxyServer?
    @ObservationIgnored private var pendingBatch: [NetworkCaptureEntry] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private let inMemoryOnly: Bool

    init(inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        self.caManager = LocalDevCAManager(inMemoryOnly: inMemoryOnly)
        self.systemProxyManager = SystemProxyManager(inMemoryOnly: inMemoryOnly)
        refreshLANInterfaces()
        if !inMemoryOnly {
            let mgr = systemProxyManager
            Task { await mgr.restoreIfDirtyOnStartup() }
        }
    }

    var selectedInterface: LANInterfaceOption? {
        if let matched = availableInterfaces.first(where: { $0.id == selectedInterfaceID }) {
            return matched
        }
        return availableInterfaces.first
    }

    var activeIPAddress: String {
        selectedInterface?.ipAddress ?? "127.0.0.1"
    }

    var localSetupURLString: String { "http://127.0.0.1:\(listenPort)/setup" }

    var phoneSetupURL: String? {
        let physical = selectedInterface.flatMap { $0.isPrimaryWiFi ? $0 : nil } ?? availableInterfaces.first(where: \.isPrimaryWiFi)
        return physical.map { "http://\($0.ipAddress):\(listenPort)/setup" }
    }

    func frequentTLSFailure(excluding domains: [String]) -> (host: String, count: Int)? {
        guard tlsHandshakeFailureCount >= 3 else { return nil }
        var counts: [String: Int] = [:]
        var recovered = Set<String>()
        for item in entries.suffix(200).reversed() {
            let host = item.host.lowercased()
            if item.kind == .httpsDecrypted { recovered.insert(host) }
            if item.kind == .tlsPinnedError, !recovered.contains(host) {
                counts[host, default: 0] += 1
            }
        }
        return counts.filter {
            $0.value >= 3 && LocalDevCAManager.sanitizedHostForCert($0.key) == $0.key &&
            !NetworkProxyServer.shouldBypassDecryption(host: $0.key, decryptHTTPS: true, userBypassDomains: domains)
        }.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }.map { ($0.key, $0.value) }
    }

    var setupPageURLString: String {
        "http://\(activeIPAddress):\(listenPort)/setup"
    }

    var certDownloadURLString: String {
        "http://\(activeIPAddress):\(listenPort)/ca"
    }

    var selectedEntry: NetworkCaptureEntry? {
        guard let id = selectedEntryID else { return nil }
        return entries.first(where: { $0.id == id })
    }

    var diffBaselineEntry: NetworkCaptureEntry? {
        guard let id = diffBaselineEntryID else { return nil }
        return entries.first(where: { $0.id == id })
    }

    func toggleStar(id: UUID) {
        if starredIDs.contains(id) {
            starredIDs.remove(id)
        } else {
            starredIDs.insert(id)
        }
    }

    func isStarred(_ id: UUID) -> Bool {
        starredIDs.contains(id)
    }

    func toggleSort(column: NetworkSortColumn) {
        if sortColumn == column {
            sortDirection.toggle()
        } else {
            sortColumn = column
            sortDirection = (column == .time) ? .ascending : .descending
        }
    }

    func refreshLANInterfaces() {
        let discovered = NetworkProxyServer.discoverLANInterfaces()
        availableInterfaces = discovered
        if selectedInterfaceID.isEmpty || !discovered.contains(where: { $0.id == selectedInterfaceID }) {
            selectedInterfaceID = discovered.first?.id ?? ""
        }
    }

    func startProxy(
        preferredPort customPort: UInt16? = nil,
        mockRules: [NetworkMockRule],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) async {
        guard !isRunning && !isStarting else { return }
        if let customPort, customPort >= 1024 {
            self.preferredPort = customPort
        }
        isStarting = true
        lastError = nil
        showStopWiFiReminder = false
        refreshLANInterfaces()

        let server = NetworkProxyServer(caManager: caManager)
        await server.updateConfiguration(
            decryptHTTPS: decryptHTTPS,
            mockRules: mockRules,
            mapRemoteRules: mapRemoteRules,
            userBypassDomains: bypassDomains,
            throttlingProfile: throttlingProfile,
            throttlingScopedHosts: throttlingScopedToPinnedDomains ? pinnedDomains : []
        )
        await server.setCaptureHandler { [weak self] entry in
            Task { @MainActor [weak self] in
                self?.enqueueCapturedEntry(entry)
            }
        }
        await server.setCertDownloadHandler { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hasServedCertDownload = true
            }
        }
        await server.setClientActivityHandler { [weak self] clientIP in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.totalAcceptedConnections += 1
                let clean = clientIP.replacingOccurrences(of: "::ffff:", with: "")
                if !clean.isEmpty && clean != "127.0.0.1" && clean != "::1" && !self.connectedClientIPs.contains(clean) {
                    self.connectedClientIPs.append(clean)
                    if self.connectedClientIPs.count > 8 {
                        self.connectedClientIPs.removeFirst()
                    }
                }
            }
        }

        do {
            // 预先确保根证书存在，避免 iPhone 首次扫码下载时等待，并缓存 .cer 路径供 AirDrop 隔空投送
            if !inMemoryOnly, let ca = try? await caManager.ensureRootCA() {
                self.rootCertFilePath = ca.certPath
            }
            let boundPort = try await server.start(preferredPort: self.preferredPort)
            self.proxyServer = server
            self.listenPort = boundPort
            self.isRunning = true
            self.isStarting = false
        } catch {
            self.lastError = error.localizedDescription
            self.isRunning = false
            self.isStarting = false
        }
    }

    func switchPort(
        to newPort: UInt16,
        mockRules: [NetworkMockRule],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) async {
        guard newPort >= 1024 else { return }
        let wasSysProxy = systemProxyEnabled
        preferredPort = newPort
        if isRunning {
            await stopProxy()
            guard !isRunning else { return }
            showStopWiFiReminder = false
            await startProxy(
                preferredPort: newPort,
                mockRules: mockRules,
                mapRemoteRules: mapRemoteRules,
                bypassDomains: bypassDomains,
                pinnedDomains: pinnedDomains
            )
            if wasSysProxy && isRunning {
                _ = await setSystemProxy(enabled: true)
            }
        } else {
            listenPort = newPort
        }
    }

    /// 一键检测本机环回与局域网 IP 代理监听通道是否畅通，帮助排查是「电脑未监听」还是「手机 Wi-Fi/防火墙阻断」
    func runLocalSelfTest() async -> (succeeded: Bool, detail: String) {
        guard isRunning else {
            return (false, "代理尚未开启，请先点击左上角「开启抓包」。")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3
        cfg.connectionProxyDictionary = [:] // 直连本机端口，不受 Mac 系统代理干扰
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        guard let localURL = URL(string: "http://127.0.0.1:\(listenPort)/health") else {
            return (false, "代理地址无效")
        }
        do {
            let (_, resp) = try await session.data(from: localURL)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                return (false, "本机 127.0.0.1:\(listenPort) 返回异常状态，请尝试更换端口。")
            }
        } catch {
            return (false, "本机端口 \(listenPort) 无法访问：\(error.localizedDescription)")
        }

        if activeIPAddress != "127.0.0.1",
           let lanURL = URL(string: "http://\(activeIPAddress):\(listenPort)/health") {
            do {
                let (_, lanResp) = try await session.data(from: lanURL)
                if (lanResp as? HTTPURLResponse)?.statusCode == 200 {
                    return (true, "自检通过！本机局域网地址 \(activeIPAddress):\(listenPort) 监听正常。若手机仍无数据，请检查 iPhone 是否同一 Wi-Fi、关闭手机 VPN 及允许 macOS 防火墙放行。")
                }
            } catch {
                return (false, "本机环回正常，但局域网 IP \(activeIPAddress):\(listenPort) 不可达，请检查是否选错网卡或被系统防火墙拦截。")
            }
        }
        return (true, "本机监听端口 \(listenPort) 正常，请确认 Mac 已连接 Wi-Fi。")
    }

    func stopProxy() async {
        let hadTraffic = hasReceivedFirstTraffic
        let hadRemotePhoneClient = connectedClientIPs.contains { $0 != "127.0.0.1" && $0 != "::1" }
        if systemProxyEnabled {
            guard await systemProxyManager.restoreSystemProxy() else {
                lastError = "系统代理尚未还原，已保留监听和备份，请检查网络设置后重试"
                return
            }
            systemProxyEnabled = false
        }
        if let server = proxyServer {
            await server.stop()
        }
        proxyServer = nil
        isRunning = false
        if hadTraffic && hadRemotePhoneClient {
            showStopWiFiReminder = true
        }
    }

    func setSystemProxy(enabled: Bool) async -> (succeeded: Bool, message: String) {
        guard !isTogglingSystemProxy else { return (false, "正在切换系统代理，请稍候") }
        isTogglingSystemProxy = true
        defer { isTogglingSystemProxy = false }
        if enabled {
            guard isRunning else {
                return (false, "请先开启抓包代理后再托管本机/模拟器系统代理")
            }
            let res = await systemProxyManager.enableSystemProxy(host: "127.0.0.1", port: listenPort)
            systemProxyEnabled = res.succeeded
            return res
        } else {
            guard await systemProxyManager.restoreSystemProxy() else {
                return (false, "系统代理未完全还原，已保留备份，请检查网络设置后重试")
            }
            systemProxyEnabled = false
            return (true, "已安全还原 macOS 本机与模拟器原系统代理配置")
        }
    }

    func syncProxyRules(
        mockRules: [NetworkMockRule],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) {
        guard let server = proxyServer else { return }
        let decrypt = decryptHTTPS
        let profile = throttlingProfile
        let scopedHosts = throttlingScopedToPinnedDomains ? pinnedDomains : []
        Task {
            await server.updateConfiguration(
                decryptHTTPS: decrypt,
                mockRules: mockRules,
                mapRemoteRules: mapRemoteRules,
                userBypassDomains: bypassDomains,
                throttlingProfile: profile,
                throttlingScopedHosts: scopedHosts
            )
        }
    }

    /// 一键将本机联调根证书静默信任到已启动的 iOS 模拟器（零手动配置，直接抓模拟器 HTTPS）
    func installRootCAIntoBootedSimulator() async -> (succeeded: Bool, message: String) {
        guard !inMemoryOnly else { return (false, "内存模式不支持导出证书") }
        do {
            let ca = try await caManager.ensureRootCA()
            self.rootCertFilePath = ca.certPath
            let res = await ShellRunner.inspect(
                executable: "/usr/bin/xcrun",
                arguments: ["simctl", "keychain", "booted", "add-root-cert", ca.certPath],
                timeout: .seconds(15)
            )
            if res.succeeded {
                hasServedCertDownload = true
                return (true, "已成功将本机联调根证书一键信任至当前运行中的 iOS 模拟器！重启模拟器内 App 即可抓包。")
            }
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if errText.localizedCaseInsensitiveContains("No devices are booted") {
                return (false, "未检测到已启动的 iOS 模拟器，请先在 Xcode 中启动任意模拟器后再试。")
            }
            return (false, "写入模拟器证书失败：\(errText.isEmpty ? "未知错误" : errText)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func resetLocalCA() async -> (succeeded: Bool, message: String) {
        do {
            let ca = try await caManager.resetRootCA()
            self.rootCertFilePath = ca.certPath
            return (true, "已重新生成本机专属联调根证书，请在 iPhone 上重新扫码安装并信任")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func exportRootCertificateData() async -> Data? {
        try? await caManager.ensureRootCA().certDERData
    }

    // MARK: - 60ms 批量入队（锁 60fps）

    func enqueueCapturedEntry(_ entry: NetworkCaptureEntry) {
        if isCapturePaused && !entry.isMarker { return }
        pendingBatch.append(entry)
        if flushTask == nil {
            flushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                self?.flushPendingBatch()
            }
        }
    }

    func flushPendingBatch() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingBatch.isEmpty else { return }
        let incoming = pendingBatch
        pendingBatch.removeAll(keepingCapacity: true)

        for item in incoming {
            if !item.isMarker {
                totalCapturedCount += 1
                if !hasReceivedFirstTraffic {
                    hasReceivedFirstTraffic = true
                }
                if item.kind == .mocked {
                    mockedHitCount += 1
                    if let name = item.matchedMockRuleName {
                        mockRuleHitCounts[name, default: 0] += 1
                    }
                }
                if item.kind == .mappedRemote {
                    mappedRemoteHitCount += 1
                    if let name = item.mappedRemoteRuleName {
                        mapRemoteRuleHitCounts[name, default: 0] += 1
                    }
                }
                if item.isError {
                    errorHitCount += 1
                }
                if item.kind == .tlsPinnedError {
                    tlsHandshakeFailureCount += 1
                }
                if item.kind == .httpsDecrypted || item.kind == .mappedRemote || (item.kind == .mocked && item.scheme == "https") {
                    hasDecryptedAnyHTTPS = true
                }
            }
            if let existingIdx = entries.firstIndex(where: { $0.id == item.id }) {
                entries[existingIdx] = item
            } else {
                entries.append(item)
            }
        }

        if entries.count > Self.maxEntries {
            let overflow = entries.count - Self.maxEntries
            entries.removeFirst(overflow)
            if let sel = selectedEntryID, !entries.contains(where: { $0.id == sel }) {
                selectedEntryID = nil
            }
        }
        enforcePayloadMemoryBudget()
    }

    /// 当捕获了大量图片/大 JSON 响应时，按时间从旧到新释放超出 64 MB 预算的原始正文，保留列表元数据与当前选中项，防止长时间抓包内存膨胀
    private func enforcePayloadMemoryBudget() {
        var totalBytes = 0
        for item in entries {
            totalBytes += item.requestBodyData.count + item.responseBodyData.count
        }
        guard totalBytes > Self.maxTotalPayloadBytes else { return }
        for idx in entries.indices where totalBytes > Self.maxTotalPayloadBytes {
            if entries[idx].id == selectedEntryID { continue }
            let freed = entries[idx].requestBodyData.count + entries[idx].responseBodyData.count
            guard freed > 0 else { continue }
            entries[idx].requestBodyData = Data()
            entries[idx].responseBodyData = Data()
            entries[idx].responseBodyTruncated = true
            totalBytes -= freed
        }
    }

    /// 供测试或手动插入同步写入
    func appendEntryImmediately(_ entry: NetworkCaptureEntry) {
        pendingBatch.append(entry)
        flushPendingBatch()
    }

    func addTimelineMarker(label: String = "") {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "操作节点标记 · \(df.string(from: Date()))" : "\(trimmed) · \(df.string(from: Date()))"
        let marker = NetworkCaptureEntry(
            method: "MARK",
            scheme: "local",
            host: "marker",
            port: 0,
            path: "/",
            markerLabel: title
        )
        appendEntryImmediately(marker)
    }

    func clearEntries(keepStarred: Bool = false) {
        flushTask?.cancel()
        flushTask = nil
        pendingBatch.removeAll()
        if keepStarred && !starredIDs.isEmpty {
            entries.removeAll { !starredIDs.contains($0.id) }
            if let sel = selectedEntryID, !entries.contains(where: { $0.id == sel }) {
                selectedEntryID = nil
            }
            if let base = diffBaselineEntryID, !entries.contains(where: { $0.id == base }) {
                diffBaselineEntryID = nil
            }
            recomputeCounters()
            return
        }
        entries.removeAll()
        starredIDs.removeAll()
        selectedEntryID = nil
        diffBaselineEntryID = nil
        selectedHostFilter = nil
        selectedPathPrefixFilter = nil
        totalCapturedCount = 0
        mockedHitCount = 0
        mappedRemoteHitCount = 0
        errorHitCount = 0
        tlsHandshakeFailureCount = 0
        hasDecryptedAnyHTTPS = false
        mockRuleHitCounts.removeAll()
        mapRemoteRuleHitCounts.removeAll()
    }

    func clearEntries(forHost host: String) {
        let lower = host.lowercased()
        entries.removeAll { !$0.isMarker && $0.host.lowercased() == lower }
        if let sel = selectedEntryID, !entries.contains(where: { $0.id == sel }) {
            selectedEntryID = nil
        }
        if let base = diffBaselineEntryID, !entries.contains(where: { $0.id == base }) {
            diffBaselineEntryID = nil
        }
        if selectedHostFilter?.lowercased() == lower {
            selectedHostFilter = nil
            selectedPathPrefixFilter = nil
        }
        recomputeCounters()
    }

    private func recomputeCounters() {
        var total = 0
        var mocked = 0
        var mapped = 0
        var err = 0
        var tlsErr = 0
        var mockHits: [String: Int] = [:]
        var mapHits: [String: Int] = [:]
        for item in entries where !item.isMarker {
            total += 1
            if item.kind == .mocked {
                mocked += 1
                if let n = item.matchedMockRuleName { mockHits[n, default: 0] += 1 }
            }
            if item.kind == .mappedRemote {
                mapped += 1
                if let n = item.mappedRemoteRuleName { mapHits[n, default: 0] += 1 }
            }
            if item.isError { err += 1 }
            if item.kind == .tlsPinnedError { tlsErr += 1 }
        }
        totalCapturedCount = total
        mockedHitCount = mocked
        mappedRemoteHitCount = mapped
        errorHitCount = err
        tlsHandshakeFailureCount = tlsErr
        mockRuleHitCounts = mockHits
        mapRemoteRuleHitCounts = mapHits
    }

    func replaySelectedEntry() async {
        guard let entry = selectedEntry, !entry.isMarker, !isReplaying else { return }
        isReplaying = true
        let replayed = await NetworkProxyServer.replay(entry: entry)
        isReplaying = false
        appendEntryImmediately(replayed)
        selectedEntryID = replayed.id
    }

    /// 修改参数后重新发起请求（Edit & Replay），自动记录为一条新的 REPLAY 捕获项
    func replayEditedRequest(
        method: String,
        urlString: String,
        headers: [(key: String, value: String)],
        bodyText: String
    ) async {
        guard !isReplaying, let comps = URLComponents(string: urlString),
              let host = comps.host, !host.isEmpty else { return }
        let scheme = comps.scheme ?? "https"
        let port = comps.port ?? (scheme == "https" ? 443 : 80)
        let path = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
        let query = comps.percentEncodedQuery ?? ""
        let draft = NetworkCaptureEntry(
            method: method.uppercased(),
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            query: query,
            requestHeaders: headers,
            requestBodyData: Data(bodyText.utf8)
        )
        isReplaying = true
        let replayed = await NetworkProxyServer.replay(entry: draft)
        isReplaying = false
        appendEntryImmediately(replayed)
        selectedEntryID = replayed.id
    }

    /// 按主机域名汇总统计（供 Charles / Proxyman 风格「按域名分组」视图使用）
    func domainSummaries() -> [(host: String, count: Int, errorCount: Int)] {
        var counts: [String: (count: Int, err: Int)] = [:]
        for entry in entries where !entry.isMarker && !entry.host.isEmpty {
            var cur = counts[entry.host] ?? (0, 0)
            cur.count += 1
            if entry.isError { cur.err += 1 }
            counts[entry.host] = cur
        }
        return counts
            .map { (host: $0.key, count: $0.value.count, errorCount: $0.value.err) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.host < rhs.host
            }
    }

    /// 按主机域名汇总统计（支持二级路径分支统计，供 Charles 风格路径树使用）
    func domainPathSummaries(forHost host: String) -> [(prefix: String, count: Int, errorCount: Int)] {
        let lower = host.lowercased()
        var counts: [String: (count: Int, err: Int)] = [:]
        for entry in entries where !entry.isMarker && entry.host.lowercased() == lower {
            let comps = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            let prefix = comps.isEmpty ? "/" : "/\(comps[0])"
            var cur = counts[prefix] ?? (0, 0)
            cur.count += 1
            if entry.isError { cur.err += 1 }
            counts[prefix] = cur
        }
        return counts
            .map { (prefix: $0.key, count: $0.value.count, errorCount: $0.value.err) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.prefix < rhs.prefix
            }
    }

    func count(for filter: NetworkFocusFilter, projectDomains: [String]) -> Int {
        let lowerProjectDomains = projectDomains.map { $0.lowercased() }
        return entries.reduce(0) { acc, entry in
            guard !entry.isMarker else { return acc }
            switch filter {
            case .all:
                return acc + 1
            case .projectOnly:
                if lowerProjectDomains.isEmpty { return acc + 1 }
                let h = entry.host.lowercased()
                let matched = lowerProjectDomains.contains { h == $0 || h.hasSuffix(".\($0)") }
                return acc + (matched ? 1 : 0)
            case .errorsOnly:
                return acc + (entry.isError ? 1 : 0)
            case .mockedOnly:
                return acc + ((entry.kind == .mocked || entry.kind == .mappedRemote) ? 1 : 0)
            case .starredOnly:
                return acc + (starredIDs.contains(entry.id) ? 1 : 0)
            }
        }
    }

    // MARK: - 过滤、高级查询语法与列排序

    func filteredEntries(projectDomains: [String], mutedDomains: [String] = []) -> [NetworkCaptureEntry] {
        let rawQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerProjectDomains = projectDomains.map { $0.lowercased() }
        let lowerMuted = Set(mutedDomains.map { $0.lowercased() })
        let hostFilter = selectedHostFilter?.lowercased()
        let pathPrefixFilter = selectedPathPrefixFilter?.lowercased()
        let activeMethod = methodFilter.uppercased()
        let activeType = contentTypeFilter
        let activeStatus = statusFilter
        let tokens = rawQuery.split(whereSeparator: \.isWhitespace).map { String($0).lowercased() }

        var filtered = entries.filter { entry in
            if entry.isMarker {
                // 非时间排序时隐藏分隔标记线，避免排序列表错乱
                return sortColumn == .time && sortDirection == .ascending
            }
            if let hostFilter, !hostFilter.isEmpty {
                if entry.host.lowercased() != hostFilter { return false }
                if let pathPrefixFilter, !pathPrefixFilter.isEmpty {
                    let entryPath = entry.path.lowercased()
                    if pathPrefixFilter == "/" {
                        if entryPath != "/" { return false }
                    } else if entryPath != pathPrefixFilter && !entryPath.hasPrefix("\(pathPrefixFilter)/") {
                        return false
                    }
                }
            } else if !lowerMuted.isEmpty && lowerMuted.contains(entry.host.lowercased()) {
                return false
            }

            if activeMethod != "ALL" && entry.method.uppercased() != activeMethod {
                return false
            }
            if !entry.matchesContentTypeFilter(activeType) {
                return false
            }
            switch activeStatus {
            case .all:
                break
            case .success2xx:
                guard let c = entry.statusCode, (200..<300).contains(c) else { return false }
            case .redirect3xx:
                guard let c = entry.statusCode, (300..<400).contains(c) else { return false }
            case .error4xx:
                guard let c = entry.statusCode, (400..<500).contains(c) else { return false }
            case .error5xx:
                guard (entry.statusCode ?? 0) >= 500 || entry.kind == .tlsPinnedError || entry.errorMessage != nil else { return false }
            case .slowOver1s:
                guard entry.durationMs >= 1000 else { return false }
            }

            switch focusFilter {
            case .all:
                break
            case .projectOnly:
                if !lowerProjectDomains.isEmpty {
                    let h = entry.host.lowercased()
                    let matched = lowerProjectDomains.contains { domain in
                        h == domain || h.hasSuffix(".\(domain)")
                    }
                    if !matched { return false }
                }
            case .errorsOnly:
                if !entry.isError { return false }
            case .mockedOnly:
                if entry.kind != .mocked && entry.kind != .mappedRemote { return false }
            case .starredOnly:
                if !starredIDs.contains(entry.id) { return false }
            }

            for token in tokens {
                if token.hasPrefix("-") && token.count > 1 {
                    let neg = String(token.dropFirst())
                    if entry.host.lowercased().contains(neg) || entry.path.lowercased().contains(neg) {
                        return false
                    }
                } else if token.hasPrefix("status:") {
                    let arg = String(token.dropFirst("status:".count))
                    guard let code = entry.statusCode else { return false }
                    if arg == "2xx" { if !(200..<300).contains(code) { return false } }
                    else if arg == "3xx" { if !(300..<400).contains(code) { return false } }
                    else if arg == "4xx" { if !(400..<500).contains(code) { return false } }
                    else if arg == "5xx" { if code < 500 { return false } }
                    else if !String(code).contains(arg) { return false }
                } else if token.hasPrefix("method:") {
                    let arg = String(token.dropFirst("method:".count))
                    if !entry.method.lowercased().contains(arg) { return false }
                } else if token.hasPrefix("host:") {
                    let arg = String(token.dropFirst("host:".count))
                    if !entry.host.lowercased().contains(arg) { return false }
                } else {
                    let matchesText = entry.host.lowercased().contains(token)
                        || entry.path.lowercased().contains(token)
                        || entry.query.lowercased().contains(token)
                        || entry.method.lowercased().contains(token)
                        || (entry.statusCode.map { String($0).contains(token) } ?? false)
                        || (entry.matchedMockRuleName?.lowercased().contains(token) ?? false)
                        || (entry.mappedRemoteRuleName?.lowercased().contains(token) ?? false)
                    if !matchesText { return false }
                }
            }
            return true
        }

        if sortColumn != .time || sortDirection != .ascending {
            let asc = sortDirection == .ascending
            filtered.sort { lhs, rhs in
                switch sortColumn {
                case .time:
                    return asc ? (lhs.timestamp < rhs.timestamp) : (lhs.timestamp > rhs.timestamp)
                case .status:
                    let lc = lhs.statusCode ?? -1
                    let rc = rhs.statusCode ?? -1
                    if lc != rc { return asc ? (lc < rc) : (lc > rc) }
                    return lhs.timestamp < rhs.timestamp
                case .duration:
                    if lhs.durationMs != rhs.durationMs {
                        return asc ? (lhs.durationMs < rhs.durationMs) : (lhs.durationMs > rhs.durationMs)
                    }
                    return lhs.timestamp < rhs.timestamp
                case .size:
                    let ls = max(lhs.totalResponseBytes, Int64(lhs.responseBodyData.count))
                    let rs = max(rhs.totalResponseBytes, Int64(rhs.responseBodyData.count))
                    if ls != rs { return asc ? (ls < rs) : (ls > rs) }
                    return lhs.timestamp < rhs.timestamp
                }
            }
        }
        return filtered
    }

    /// 导入标准 HAR 1.2 文件（兼容 Chrome DevTools / Charles / Proxyman 导出的 `.har`）并追加到当前工作台
    @discardableResult
    func importHARData(_ data: Data) -> Int {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let log = root["log"] as? [String: Any],
              let rawEntries = log["entries"] as? [[String: Any]] else {
            return 0
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFallback = ISO8601DateFormatter()

        var importedCount = 0
        for item in rawEntries {
            guard let req = item["request"] as? [String: Any],
                  let urlStr = req["url"] as? String,
                  let comps = URLComponents(string: urlStr),
                  let host = comps.host, !host.isEmpty else { continue }

            let method = (req["method"] as? String ?? "GET").uppercased()
            let scheme = (comps.scheme ?? "https").lowercased()
            let port = comps.port ?? (scheme == "https" ? 443 : 80)
            let path = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
            let query = comps.percentEncodedQuery ?? ""

            var reqHeaders: [(key: String, value: String)] = []
            if let hs = req["headers"] as? [[String: Any]] {
                for h in hs {
                    if let name = h["name"] as? String, let val = h["value"] as? String {
                        reqHeaders.append((key: name, value: val))
                    }
                }
            }
            var reqBodyData = Data()
            if let postData = req["postData"] as? [String: Any], let text = postData["text"] as? String {
                reqBodyData = Data(text.utf8)
            }

            let resp = item["response"] as? [String: Any]
            let statusCode = resp?["status"] as? Int
            let statusReasonRaw = resp?["statusText"] as? String ?? ""
            let statusReason = statusReasonRaw.isEmpty
                ? (statusCode.map { NetworkProxyServer.standardHTTPReasonPhrase(for: $0) } ?? "")
                : statusReasonRaw

            var respHeaders: [(key: String, value: String)] = []
            if let hs = resp?["headers"] as? [[String: Any]] {
                for h in hs {
                    if let name = h["name"] as? String, let val = h["value"] as? String {
                        respHeaders.append((key: name, value: val))
                    }
                }
            }
            var respBodyData = Data()
            var totalBytes: Int64 = 0
            if let content = resp?["content"] as? [String: Any] {
                if let size = content["size"] as? Int { totalBytes = Int64(size) }
                if let text = content["text"] as? String {
                    if (content["encoding"] as? String)?.lowercased() == "base64",
                       let decoded = Data(base64Encoded: text) {
                        respBodyData = decoded
                    } else {
                        respBodyData = Data(text.utf8)
                    }
                }
                if respHeaders.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }) == nil,
                   let mime = content["mimeType"] as? String, !mime.isEmpty {
                    respHeaders.append((key: "Content-Type", value: mime))
                }
            }
            totalBytes = max(totalBytes, Int64(respBodyData.count))

            let durationMs: Int = {
                if let d = item["time"] as? Double { return max(0, Int(d.rounded())) }
                if let i = item["time"] as? Int { return max(0, i) }
                return 0
            }()
            let startedAt: Date = {
                if let s = item["startedDateTime"] as? String {
                    return iso.date(from: s) ?? isoFallback.date(from: s) ?? Date()
                }
                return Date()
            }()

            let entry = NetworkCaptureEntry(
                timestamp: startedAt,
                method: method,
                scheme: scheme,
                host: host,
                port: port,
                path: path,
                query: query,
                statusCode: statusCode,
                statusReason: statusReason,
                durationMs: durationMs,
                requestHeaders: reqHeaders,
                requestBodyData: Data(reqBodyData.prefix(NetworkProxyServer.maxCaptureBodyBytes)),
                responseHeaders: respHeaders,
                responseBodyData: Data(respBodyData.prefix(NetworkProxyServer.maxCaptureBodyBytes)),
                responseBodyTruncated: respBodyData.count > NetworkProxyServer.maxCaptureBodyBytes,
                totalResponseBytes: totalBytes,
                kind: scheme == "https" ? .httpsDecrypted : .http,
                clientIP: "HAR 导入"
            )
            pendingBatch.append(entry)
            importedCount += 1
        }
        if importedCount > 0 {
            flushPendingBatch()
            if selectedEntryID == nil {
                selectedEntryID = entries.first(where: { !$0.isMarker })?.id
            }
        }
        return importedCount
    }

    // MARK: - 纯函数工具：脱敏 / cURL / QA 缺陷单 / HAR / Pretty JSON

    static let sensitiveHeaderKeys: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie",
        "x-token", "token", "x-auth-token", "x-api-key", "api-key", "apikey"
    ]

    static func isSensitiveHeader(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitiveHeaderKeys.contains(lower) { return true }
        return lower.contains("token") || lower.contains("secret") || lower.contains("password") || lower.contains("cookie")
    }

    static func displayHeaderValue(name: String, value: String, maskSensitive: Bool) -> String {
        guard maskSensitive && isSensitiveHeader(name) else { return value }
        if value.count <= 8 { return "••••••••" }
        return "\(value.prefix(4))••••\(value.suffix(4))"
    }

    static func generateCurl(for entry: NetworkCaptureEntry, maskSensitive: Bool) -> String {
        var parts: [String] = ["curl -X \(entry.method)"]
        let escapedURL = entry.fullURL.replacingOccurrences(of: "'", with: "'\\''")
        parts.append("'\(escapedURL)'")
        for header in entry.requestHeaders {
            let lower = header.key.lowercased()
            if lower == "host" || lower == "content-length" || lower == "accept-encoding" { continue }
            let val = displayHeaderValue(name: header.key, value: header.value, maskSensitive: maskSensitive)
                .replacingOccurrences(of: "'", with: "'\\''")
            parts.append("-H '\(header.key): \(val)'")
        }
        if !entry.requestBodyData.isEmpty,
           let bodyStr = String(data: entry.requestBodyData, encoding: .utf8),
           !bodyStr.isEmpty {
            let escapedBody = bodyStr.replacingOccurrences(of: "'", with: "'\\''")
            parts.append("--data-raw '\(escapedBody)'")
        }
        return parts.joined(separator: " \\\n  ")
    }

    static func generateQABugMarkdown(
        for entry: NetworkCaptureEntry,
        appName: String,
        deviceName: String
    ) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let statusLine = entry.statusCode.map { "HTTP \($0) \(entry.statusReason)" } ?? (entry.errorMessage ?? entry.kind.badgeText)
        let reqPreview = prettyPrintedJSON(from: entry.requestBodyData)
            ?? String(data: entry.requestBodyData.prefix(2000), encoding: .utf8)
            ?? ""
        let respPreview = prettyPrintedJSON(from: entry.responseBodyData)
            ?? String(data: entry.responseBodyData.prefix(4000), encoding: .utf8)
            ?? ""

        var lines: [String] = [
            "### 接口异常缺陷记录（自动脱敏）",
            "",
            "- **应用**：\(appName.isEmpty ? "iOS App" : appName)",
            "- **设备**：\(deviceName.isEmpty ? "真机" : deviceName)",
            "- **时间**：\(df.string(from: entry.timestamp))",
            "- **接口**：`\(entry.method) \(entry.fullURL)`",
            "- **结果**：`\(statusLine)` · 耗时 `\(entry.durationMs) ms` · 响应 `\(entry.formattedSize)`"
        ]
        if let mockName = entry.matchedMockRuleName {
            lines.append("- **Mock 命中**：\(mockName)")
        }
        if let err = entry.errorMessage {
            lines.append("- **错误详情**：\(err)")
        }
        if !reqPreview.isEmpty {
            lines.append("")
            lines.append("#### 请求体")
            lines.append("```json")
            lines.append(String(reqPreview.prefix(2000)))
            lines.append("```")
        }
        if !respPreview.isEmpty {
            lines.append("")
            lines.append("#### 响应体")
            lines.append("```json")
            lines.append(String(respPreview.prefix(4000)))
            lines.append("```")
        }
        lines.append("")
        lines.append("#### 复现命令（已隐藏敏感凭证）")
        lines.append("```bash")
        lines.append(generateCurl(for: entry, maskSensitive: true))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    static func exportRedactedHAR(entries: [NetworkCaptureEntry]) -> Data? {
        let iso = ISO8601DateFormatter()
        let harEntries: [[String: Any]] = entries.filter { !$0.isMarker }.map { entry in
            let reqHeaders: [[String: String]] = entry.requestHeaders.map { h in
                [
                    "name": h.key,
                    "value": displayHeaderValue(name: h.key, value: h.value, maskSensitive: true)
                ]
            }
            let respHeaders: [[String: String]] = entry.responseHeaders.map { h in
                [
                    "name": h.key,
                    "value": displayHeaderValue(name: h.key, value: h.value, maskSensitive: true)
                ]
            }
            let respText = String(data: entry.responseBodyData.prefix(256 * 1024), encoding: .utf8) ?? ""
            return [
                "startedDateTime": iso.string(from: entry.timestamp),
                "time": entry.durationMs,
                "request": [
                    "method": entry.method,
                    "url": entry.fullURL,
                    "httpVersion": "HTTP/1.1",
                    "headers": reqHeaders,
                    "bodySize": entry.requestBodyData.count
                ],
                "response": [
                    "status": entry.statusCode ?? 0,
                    "statusText": entry.statusReason,
                    "httpVersion": "HTTP/1.1",
                    "headers": respHeaders,
                    "content": [
                        "size": entry.totalResponseBytes,
                        "mimeType": entry.responseContentType,
                        "text": respText
                    ],
                    "bodySize": entry.totalResponseBytes
                ]
            ]
        }
        let root: [String: Any] = [
            "log": [
                "version": "1.2",
                "creator": [
                    "name": "IPA Builder Network Debugger",
                    "version": "1.5.0"
                ],
                "entries": harEntries
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    static func prettyPrintedJSON(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let cleaned = stripUTF8BOM(data)
        guard let obj = try? JSONSerialization.jsonObject(with: cleaned, options: [.fragmentsAllowed]),
              JSONSerialization.isValidJSONObject(obj),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: pretty, encoding: .utf8) else {
            return nil
        }
        return str
    }

    // MARK: - 全格式响应体/请求体智能解码器（兼容 Gzip / UTF-8 BOM / GB18030 / JSONP / 表单 / 图片 / 二进制 Hex）

    enum DecodedBodyKind: String, Sendable, Equatable {
        case empty = "空内容"
        case json = "JSON"
        case jsonp = "JSONP"
        case html = "HTML"
        case xml = "XML"
        case javascript = "JavaScript"
        case css = "CSS"
        case formURLEncoded = "表单"
        case m3u8 = "M3U8"
        case image = "图片"
        case text = "纯文本"
        case binary = "二进制"
    }

    struct DecodedBodyPayload: Sendable {
        let kind: DecodedBodyKind
        let encodingLabel: String
        let autoDecompressedGzip: Bool
        let effectiveData: Data
        let rawText: String
        let prettyText: String
        let isSyntaxJSON: Bool
    }

    static func decodeBodyPayload(data rawData: Data, contentType: String) -> DecodedBodyPayload {
        guard !rawData.isEmpty else {
            return DecodedBodyPayload(
                kind: .empty,
                encodingLabel: "",
                autoDecompressedGzip: false,
                effectiveData: rawData,
                rawText: "",
                prettyText: "",
                isSyntaxJSON: false
            )
        }

        let lowerCT = contentType.lowercased()
        // 1. 若响应头未声明或服务端二次压缩导致正文仍为 Gzip 魔数 (1F 8B)，自动透明解压
        var workingData = rawData
        var didGunzip = false
        if rawData.count >= 18, rawData[rawData.startIndex] == 0x1F, rawData[rawData.startIndex + 1] == 0x8B,
           let inflated = gunzip(rawData), !inflated.isEmpty {
            workingData = inflated
            didGunzip = true
        }

        // 2. 非 SVG 的图片类型直接归类为图片（SVG 走 XML 源码展示）
        if lowerCT.contains("image/") && !lowerCT.contains("svg") {
            return DecodedBodyPayload(
                kind: .image,
                encodingLabel: "Binary",
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: "",
                prettyText: "",
                isSyntaxJSON: false
            )
        }

        // 3. 明确二进制 MIME 类型（Protobuf / 音视频 / PDF / 压缩包 / 字体 / 二进制流）
        let knownBinaryMIMEs = [
            "application/octet-stream", "application/x-protobuf", "application/protobuf",
            "application/grpc", "application/pdf", "application/zip", "application/gzip",
            "video/", "audio/", "font/"
        ]
        if knownBinaryMIMEs.contains(where: { lowerCT.contains($0) }) {
            return DecodedBodyPayload(
                kind: .binary,
                encodingLabel: "Binary",
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: "",
                prettyText: "",
                isSyntaxJSON: false
            )
        }

        // 4. 多字符集解码（Content-Type charset → UTF-8 BOM/UTF-8 → GB18030/GBK → UTF-16）
        let (decodedText, encodingLabel) = decodeTextWithCharset(workingData, contentType: lowerCT)

        // 若无法按文本解码，或文本包含大量不可打印控制字符（如 Protobuf 未标 MIME），自动降级为二进制 Hex 视图，绝不显示空白！
        guard let text = decodedText, !isLikelyBinary(data: workingData, decodedSample: text) else {
            return DecodedBodyPayload(
                kind: .binary,
                encodingLabel: "Binary",
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: "",
                prettyText: "",
                isSyntaxJSON: false
            )
        }

        // 5. JSON 自动识别（含 BOM 剥离与不转义斜杠）
        if let prettyJSON = prettyPrintedJSON(from: Data(text.utf8)) {
            return DecodedBodyPayload(
                kind: .json,
                encodingLabel: encodingLabel,
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: text,
                prettyText: prettyJSON,
                isSyntaxJSON: true
            )
        }

        // 6. JSONP 自动识别：callback({...}) / callback([...])
        if let jsonpPretty = extractPrettyJSONP(from: text) {
            return DecodedBodyPayload(
                kind: .jsonp,
                encodingLabel: encodingLabel,
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: text,
                prettyText: jsonpPretty,
                isSyntaxJSON: true
            )
        }

        // 7. application/x-www-form-urlencoded 表单参数逐行美化
        if lowerCT.contains("x-www-form-urlencoded") {
            let formatted = formatFormURLEncoded(text)
            return DecodedBodyPayload(
                kind: .formURLEncoded,
                encodingLabel: encodingLabel,
                autoDecompressedGzip: didGunzip,
                effectiveData: workingData,
                rawText: text,
                prettyText: formatted,
                isSyntaxJSON: false
            )
        }

        // 8. 其余文本类格式分类（HTML / XML / JS / CSS / M3U8 / 纯文本）
        let trimmedHead = text.prefix(256).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind: DecodedBodyKind
        if lowerCT.contains("html") || trimmedHead.hasPrefix("<!doctype html") || trimmedHead.hasPrefix("<html") {
            kind = .html
        } else if lowerCT.contains("xml") || lowerCT.contains("svg") || trimmedHead.hasPrefix("<?xml") || trimmedHead.hasPrefix("<svg") {
            kind = .xml
        } else if lowerCT.contains("javascript") || lowerCT.contains("ecmascript") {
            kind = .javascript
        } else if lowerCT.contains("css") {
            kind = .css
        } else if lowerCT.contains("mpegurl") || trimmedHead.hasPrefix("#extm3u") {
            kind = .m3u8
        } else {
            kind = .text
        }

        return DecodedBodyPayload(
            kind: kind,
            encodingLabel: encodingLabel,
            autoDecompressedGzip: didGunzip,
            effectiveData: workingData,
            rawText: text,
            prettyText: text,
            isSyntaxJSON: false
        )
    }

    /// 生成 Charles / Proxyman 风格标准 16 字节对齐 Hex + ASCII 视图（默认上限 64 KB，保证 60fps）
    static func formatHexDump(_ data: Data, maxBytes: Int = 64 * 1024) -> String {
        guard !data.isEmpty else { return "" }
        let slice = data.prefix(maxBytes)
        let bytes = [UInt8](slice)
        var lines: [String] = []
        lines.reserveCapacity((bytes.count + 15) / 16 + 2)
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let end = min(offset + 16, bytes.count)
            var hexPart = ""
            var asciiPart = ""
            for i in 0..<16 {
                if offset + i < end {
                    let b = bytes[offset + i]
                    hexPart += String(format: "%02X ", b)
                    if b >= 0x20 && b <= 0x7E {
                        asciiPart.append(Character(UnicodeScalar(b)))
                    } else {
                        asciiPart.append(".")
                    }
                } else {
                    hexPart += "   "
                    asciiPart.append(" ")
                }
                if i == 7 { hexPart += " " }
            }
            lines.append(String(format: "%08X  %@ |%@|", offset, hexPart, asciiPart))
        }
        if data.count > maxBytes {
            lines.append("")
            lines.append("… 其余 \(ByteCountFormatter.string(fromByteCount: Int64(data.count - maxBytes), countStyle: .file)) 未展开，请点击右上角「导出」保存完整二进制文件。")
        }
        return lines.joined(separator: "\n")
    }

    private static func stripUTF8BOM(_ data: Data) -> Data {
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            return Data(data.dropFirst(3))
        }
        return data
    }

    private static func decodeTextWithCharset(_ data: Data, contentType: String) -> (String?, String) {
        let stripped = stripUTF8BOM(data)
        // 显式指定 GBK / GB2312 / GB18030
        if contentType.contains("gbk") || contentType.contains("gb2312") || contentType.contains("gb18030") {
            let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            if let s = String(data: stripped, encoding: gbEnc) {
                return (s, "GB18030")
            }
        }
        if contentType.contains("utf-16") || (data.count >= 2 && ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE) || (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF))) {
            if let s = String(data: data, encoding: .utf16) {
                return (s, "UTF-16")
            }
        }
        // 首选标准 UTF-8
        if let utf8 = String(data: stripped, encoding: .utf8) {
            return (utf8, data.count != stripped.count ? "UTF-8 (BOM)" : "UTF-8")
        }
        // 自动兜底中文 GB18030 / GBK
        let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gb = String(data: stripped, encoding: gbEnc) {
            return (gb, "GB18030")
        }
        // 若 Content-Type 明确是 text/*，最后尝试 ISO-8859-1
        if contentType.contains("text/") {
            if let latin = String(data: stripped, encoding: .isoLatin1) {
                return (latin, "ISO-8859-1")
            }
        }
        return (nil, "Binary")
    }

    private static func isLikelyBinary(data: Data, decodedSample: String) -> Bool {
        let sample = data.prefix(2048)
        guard !sample.isEmpty else { return false }
        var suspiciousCount = 0
        for byte in sample {
            if byte == 0x00 { return true } // NUL 字节基本可判定为二进制（UTF-16 已在前面独立处理）
            if byte < 0x09 || (byte > 0x0D && byte < 0x20) {
                suspiciousCount += 1
            }
        }
        if Double(suspiciousCount) / Double(sample.count) > 0.08 {
            return true
        }
        // 检查替换字符比例（防误判乱码）
        let sampleChars = decodedSample.prefix(1024)
        let replacementCount = sampleChars.filter { $0 == "\u{FFFD}" }.count
        return !sampleChars.isEmpty && Double(replacementCount) / Double(sampleChars.count) > 0.15
    }

    private static func extractPrettyJSONP(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let openParen = trimmed.firstIndex(of: "("),
              let closeParen = trimmed.lastIndex(of: ")"),
              openParen < closeParen else { return nil }
        let prefix = String(trimmed[..<openParen]).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, prefix.count <= 64,
              prefix.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "." || $0 == "$" }) else {
            return nil
        }
        let inner = String(trimmed[trimmed.index(after: openParen)..<closeParen]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (inner.hasPrefix("{") && inner.hasSuffix("}")) || (inner.hasPrefix("[") && inner.hasSuffix("]")) else {
            return nil
        }
        return prettyPrintedJSON(from: Data(inner.utf8))
    }

    private static func formatFormURLEncoded(_ text: String) -> String {
        let pairs = text.split(separator: "&")
        guard !pairs.isEmpty else { return text }
        return pairs.map { pair -> String in
            let kv = pair.split(separator: "=", maxSplits: 1)
            let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
            let v = kv.count > 1
                ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1]))
                : ""
            return "\(k) = \(v)"
        }.joined(separator: "\n")
    }

    /// 零外部依赖 Gzip 解压（zlib `inflateInit2_` with `16 + MAX_WBITS`，带 8 MB 解压炸弹防护上限）
    static func gunzip(_ data: Data, maxOutputBytes: Int = 8 * 1024 * 1024) -> Data? {
        guard data.count >= 18 else { return nil }
        var stream = z_stream()
        var status = inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        let success: Bool = data.withUnsafeBytes { rawBuf in
            guard let basePtr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: basePtr)
            stream.avail_in = uInt(data.count)

            while status == Z_OK {
                let produced: Int = outBuffer.withUnsafeMutableBytes { outRaw in
                    guard let outPtr = outRaw.bindMemory(to: Bytef.self).baseAddress else { return -1 }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced < 0 { return false }
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        output.append(outBuffer, count: maxOutputBytes - output.count)
                        return true
                    }
                    output.append(outBuffer, count: produced)
                }
            }
            return status == Z_STREAM_END || !output.isEmpty
        }
        return success ? output : nil
    }
}
