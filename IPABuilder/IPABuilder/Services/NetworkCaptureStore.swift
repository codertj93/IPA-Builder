import Foundation
import Observation
import zlib

/// 真机 App 网络抓包与联调状态仓库（纯内存 2,000 条环形上限，60ms 批量合帧）
@Observable
final class NetworkCaptureStore {
    nonisolated static let maxEntries = 2000
    /// 内存安全预算：所有已捕获请求与响应正文总量不超过 64 MB，超出时自动释放最旧记录正文（保留状态与请求头元数据）
    nonisolated static let maxTotalPayloadBytes = 64 * 1024 * 1024

    var isRunning: Bool = false
    var isStarting: Bool = false
    var preferredPort: UInt16 = 8888
    var listenPort: UInt16 = 8888
    var decryptHTTPS: Bool = true
    var selectiveHTTPS = false
    var decryptionHosts = Set<String>()
    var sessionBypass = Set<String>()
    var httpsModeTitle: String {
        guard decryptHTTPS else { return "仅转发" }
        return selectiveHTTPS ? "按需解密" : "全局解密"
    }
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
    private(set) var isStopping = false
    private(set) var needsProxyRestore = false
    var proxyBusy: Bool { isStarting || isStopping || isTogglingSystemProxy }
    var shouldEnableSystemProxy: Bool { !systemProxyEnabled && !needsProxyRestore }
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

    /// 跨主窗口 Tab 与独立抓包窗口共享的单一实时断点队列
    let breakpointQueue = BreakpointQueueStore()
    /// 纯内存会话快照库（最多 5 份 / ≤ 32 MiB，绝不落盘）
    var sessionSnapshots = NetworkSessionSnapshotVault()
    /// 供全局快捷命令面板 (⌘K) 跨页直达弹窗的一次性触发标记
    var pendingOpenDiagnosticsSheet: Bool = false
    var pendingOpenSessionDiffSheet: Bool = false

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
    @ObservationIgnored private var retainedBytes = 0
    @ObservationIgnored private var retainedIDs = Set<UUID>()
    @ObservationIgnored private var pendingBatch: [NetworkCaptureEntry] = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private let inMemoryOnly: Bool

    /// 单调递增修订号（保持可观察，确保缓存命中时 SwiftUI 视图仍注册批量级观察依赖）+ 批汇总/过滤记忆化缓存
    private(set) var entriesRevision: UInt64 = 0
    private var starredRevision: UInt64 = 0
    @ObservationIgnored private var cachedDomainSummariesRevision: UInt64 = .max
    @ObservationIgnored private var cachedDomainSummaries: [(host: String, count: Int, errorCount: Int)] = []
    @ObservationIgnored private var cachedDomainSummaryMap: [String: (host: String, count: Int, errorCount: Int)] = [:]
    @ObservationIgnored private var cachedFilterKey: FilterCacheKey? = nil
    @ObservationIgnored private var cachedFilteredEntries: [NetworkCaptureEntry] = []
    @ObservationIgnored private var cachedFocusCountsKey: FocusCountsCacheKey? = nil
    @ObservationIgnored private var cachedFocusCounts: [NetworkFocusFilter: Int] = [:]

    private struct FilterCacheKey: Equatable {
        let entriesRevision: UInt64
        let starredRevision: UInt64
        let focusFilter: NetworkFocusFilter
        let contentTypeFilter: NetworkContentTypeFilter
        let statusFilter: NetworkStatusFilter
        let selectedHostFilter: String?
        let selectedPathPrefixFilter: String?
        let methodFilter: String
        let searchQuery: String
        let sortColumn: NetworkSortColumn
        let sortDirection: NetworkSortDirection
        let projectDomains: [String]
        let mutedDomains: [String]
    }

    private struct FocusCountsCacheKey: Equatable {
        let entriesRevision: UInt64
        let starredRevision: UInt64
        let projectDomains: [String]
    }

    func invalidateDerivedCaches() {
        cachedDomainSummariesRevision = .max
        cachedDomainSummaries.removeAll(keepingCapacity: true)
        cachedDomainSummaryMap.removeAll(keepingCapacity: true)
        cachedFilterKey = nil
        cachedFilteredEntries.removeAll(keepingCapacity: false)
        cachedFocusCountsKey = nil
        cachedFocusCounts.removeAll(keepingCapacity: true)
    }

    init(inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        self.caManager = LocalDevCAManager(inMemoryOnly: inMemoryOnly)
        self.systemProxyManager = SystemProxyManager(inMemoryOnly: inMemoryOnly)
        refreshLANInterfaces()
        if !inMemoryOnly {
            let mgr = systemProxyManager
            isTogglingSystemProxy = true
            Task { [weak self] in
                let restored = await mgr.restoreSystemProxy()
                guard let self else { return }
                self.needsProxyRestore = !restored
                self.isTogglingSystemProxy = false
                if !restored { self.lastError = "上次的本机代理尚未还原，请点击「重试还原」" }
            }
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

    /// 不同设备的握手不能相互抵消。
    private struct Origin: Hashable {
        let host: String
        let client: String
        let port: Int
    }

    private var sessionStart = Date.distantPast
    private var expiryTask: Task<Void, Never>?
    private var diagnosticClock = Date.distantPast

    /// - Parameters:
    ///   - domains: 已设置为直连的域名。
    ///   - now: 可注入的诊断时钟。
    /// - Returns: 同一来源在一分钟内连续发生至少三次的同类失败。
    func frequentTLSFailure(excluding domains: [String], now: Date = Date()) -> (host: String, count: Int)? {
        guard tlsHandshakeFailureCount >= 3 else { return nil }
        let cutoff = max(sessionStart, max(now, diagnosticClock).addingTimeInterval(-60))
        var counts: [Origin: (kind: NetworkTrafficKind, count: Int)] = [:]
        var closed = Set<Origin>()
        for item in entries.reversed() where item.timestamp > cutoff && item.scheme == "https" && item.clientIP != "HAR 导入" {
            let key = Origin(host: item.host.lowercased(), client: item.clientIP, port: item.port)
            guard !closed.contains(key) else { continue }
            if item.kind.isTLSFailure {
                if let previous = counts[key], previous.kind != item.kind {
                    closed.insert(key)
                } else {
                    counts[key] = (item.kind, (counts[key]?.count ?? 0) + 1)
                }
            } else if [.httpsDecrypted, .mappedRemote, .mocked].contains(item.kind) {
                closed.insert(key)
            }
        }
        return counts.compactMap { key, value -> (host: String, count: Int)? in
            guard value.count >= 3, LocalDevCAManager.sanitizedHostForCert(key.host) == key.host,
                  !NetworkProxyServer.shouldBypassDecryption(host: key.host, decryptHTTPS: decryptHTTPS, userBypassDomains: domains, decryptionHosts: selectiveHTTPS ? decryptionHosts : nil)
            else { return nil }
            return (key.host, value.count)
        }.max { $0.count == $1.count ? $0.host > $1.host : $0.count < $1.count }
    }

    private func scheduleExpiry() {
        guard expiryTask == nil else { return }
        expiryTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                self.diagnosticClock = Date()
                if self.frequentTLSFailure(excluding: []) == nil { break }
            }
            self?.expiryTask = nil
        }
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
        starredRevision &+= 1
        cachedFilterKey = nil
        cachedFilteredEntries.removeAll(keepingCapacity: false)
        cachedFocusCountsKey = nil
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
        breakpointRules: [NetworkBreakpointRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) async {
        guard !isRunning && !proxyBusy else { return }
        if let customPort, customPort >= 1024 {
            self.preferredPort = customPort
        }
        sessionStart = Date()
        let generation = sessionStart
        hasReceivedFirstTraffic = false
        totalAcceptedConnections = 0
        hasServedCertDownload = false
        connectedClientIPs.removeAll()
        hasDecryptedAnyHTTPS = false
        tlsHandshakeFailureCount = 0
        isStarting = true
        lastError = nil
        showStopWiFiReminder = false
        refreshLANInterfaces()

        let server = NetworkProxyServer(caManager: caManager)
        await server.setBreakpointQueue(breakpointQueue)
        await server.updateConfiguration(
            decryptHTTPS: decryptHTTPS,
            mockRules: mockRules,
            mapRemoteRules: mapRemoteRules,
            breakpointRules: breakpointRules,
            userBypassDomains: bypassDomains + sessionBypass.sorted(),
            throttlingProfile: throttlingProfile,
            throttlingScopedHosts: throttlingScopedToPinnedDomains ? pinnedDomains : [],
            decryptionHosts: selectiveHTTPS ? decryptionHosts : nil
        )
        await server.setCaptureHandler { [weak self] entry in
            Task { @MainActor [weak self] in
                guard let self, self.sessionStart == generation else { return }
                self.enqueueCapturedEntry(entry)
            }
        }
        await server.setCertDownloadHandler { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionStart == generation else { return }
                self.hasServedCertDownload = true
            }
        }
        await server.setClientActivityHandler { [weak self] clientIP in
            Task { @MainActor [weak self] in
                guard let self, self.sessionStart == generation else { return }
                let clean = clientIP.replacingOccurrences(of: "::ffff:", with: "")
                guard !clean.isEmpty && clean != "127.0.0.1" && clean != "::1" else { return }
                self.totalAcceptedConnections += 1
                if !self.connectedClientIPs.contains(clean) {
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
        breakpointRules: [NetworkBreakpointRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) async -> Bool {
        guard newPort >= 1024, !proxyBusy else { return false }
        if isRunning && newPort == listenPort { return true }
        let wasSysProxy = systemProxyEnabled
        if isRunning {
            await stopProxy()
            guard !isRunning else { return false }
            showStopWiFiReminder = false
            await startProxy(
                preferredPort: newPort,
                mockRules: mockRules,
                mapRemoteRules: mapRemoteRules,
                breakpointRules: breakpointRules,
                bypassDomains: bypassDomains,
                pinnedDomains: pinnedDomains
            )
            guard isRunning else { return false }
            if wasSysProxy {
                let result = await setSystemProxy(enabled: true)
                guard result.succeeded else {
                    lastError = result.message
                    return false
                }
            }
        } else {
            preferredPort = newPort
            listenPort = newPort
        }
        return true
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

    /// R2.3 四步连通性实证诊断（排除本机 `/health` 对客户端统计的污染、诚实报告防火墙状态、明确区分证书下载与 iOS 完全信任及 SSL Pinning）。
    func runFourStepConnectivityDiagnostics() async -> ConnectivityDiagnosticReport {
        var loopbackOK = false
        var lanOK = false
        if isRunning {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 3
            cfg.connectionProxyDictionary = [:]
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }

            if let localURL = URL(string: "http://127.0.0.1:\(listenPort)/health"),
               let (_, resp) = try? await session.data(from: localURL),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                loopbackOK = true
            }
            if activeIPAddress != "127.0.0.1",
               let lanURL = URL(string: "http://\(activeIPAddress):\(listenPort)/health"),
               let (_, lanResp) = try? await session.data(from: lanURL),
               (lanResp as? HTTPURLResponse)?.statusCode == 200 {
                lanOK = true
            } else if activeIPAddress == "127.0.0.1" {
                lanOK = loopbackOK
            }
        }
        let firewall = await ConnectivityDiagnosticsService.probeMacOSFirewallState()
        return ConnectivityDiagnosticReport(
            generatedAt: Date(),
            proxyRunning: isRunning,
            listenAddress: activeIPAddress,
            listenPort: listenPort,
            localLoopbackReachable: loopbackOK,
            lanIPReachable: lanOK,
            firewallState: firewall,
            remoteClientIPs: connectedClientIPs,
            remoteConnectionCount: totalAcceptedConnections,
            hasServedCertDownload: hasServedCertDownload,
            hasDecryptedAnyHTTPS: hasDecryptedAnyHTTPS,
            tlsHandshakeFailureCount: tlsHandshakeFailureCount
        )
    }

    func stopProxy() async {
        guard !proxyBusy else { return }
        isStopping = true
        defer { isStopping = false }
        breakpointQueue.cancelAllPendingForShutdown()
        flushPendingBatch()
        let hadTraffic = hasReceivedFirstTraffic
        let hadRemotePhoneClient = connectedClientIPs.contains { $0 != "127.0.0.1" && $0 != "::1" }
        if systemProxyEnabled || needsProxyRestore {
            guard await systemProxyManager.restoreSystemProxy() else {
                needsProxyRestore = true
                lastError = "系统代理尚未还原，已保留监听和备份，请检查网络设置后重试"
                return
            }
            needsProxyRestore = false
            systemProxyEnabled = false
        }
        if let server = proxyServer {
            await server.stop()
        }
        proxyServer = nil
        sessionStart = .distantFuture
        sessionBypass.removeAll()
        expiryTask?.cancel()
        expiryTask = nil
        isRunning = false
        if hadTraffic && hadRemotePhoneClient {
            showStopWiFiReminder = true
        }
    }

    func setSystemProxy(enabled: Bool) async -> (succeeded: Bool, message: String) {
        guard !proxyBusy else { return (false, "正在切换系统代理，请稍候") }
        isTogglingSystemProxy = true
        defer { isTogglingSystemProxy = false }
        if enabled {
            guard !needsProxyRestore else { return (false, "请先还原上次的本机代理设置") }
            if systemProxyEnabled { return (true, "本机代理已开启") }
            guard isRunning else {
                return (false, "请先开启抓包代理后再托管本机/模拟器系统代理")
            }
            let res = await systemProxyManager.enableSystemProxy(host: "127.0.0.1", port: listenPort)
            if !res.succeeded { needsProxyRestore = await systemProxyManager.needsRestoration }
            systemProxyEnabled = res.succeeded
            return res
        } else {
            guard await systemProxyManager.restoreSystemProxy() else {
                needsProxyRestore = true
                return (false, "系统代理未完全还原，已保留备份，请检查网络设置后重试")
            }
            needsProxyRestore = false
            systemProxyEnabled = false
            return (true, "已安全还原 macOS 本机与模拟器原系统代理配置")
        }
    }

    func syncProxyRules(
        mockRules: [NetworkMockRule],
        mapRemoteRules: [NetworkMapRemoteRule] = [],
        breakpointRules: [NetworkBreakpointRule] = [],
        bypassDomains: [String],
        pinnedDomains: [String] = []
    ) {
        guard let server = proxyServer else { return }
        let hosts = selectiveHTTPS ? decryptionHosts : nil
        let exclusions = bypassDomains + sessionBypass.sorted()
        let decrypt = decryptHTTPS
        let profile = throttlingProfile
        let scopedHosts = throttlingScopedToPinnedDomains ? pinnedDomains : []
        Task {
            await server.updateConfiguration(
                decryptHTTPS: decrypt,
                mockRules: mockRules,
                mapRemoteRules: mapRemoteRules,
                breakpointRules: breakpointRules,
                userBypassDomains: exclusions,
                throttlingProfile: profile,
                throttlingScopedHosts: scopedHosts,
                decryptionHosts: hosts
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

    // MARK: - 短时间合并高频网络事件

    func enqueueCapturedEntry(_ entry: NetworkCaptureEntry) {
        if isCapturePaused && !entry.isMarker { return }
        pendingBatch.append(entry)
        if flushTask == nil {
            flushTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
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
                if item.clientIP != "HAR 导入" && !hasReceivedFirstTraffic {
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
                if item.kind.isTLSFailure {
                    tlsHandshakeFailureCount += 1
                    if tlsHandshakeFailureCount >= 3 { scheduleExpiry() }
                }
                if item.clientIP != "HAR 导入", item.scheme == "https", [.httpsDecrypted, .mappedRemote, .mocked].contains(item.kind) {
                    hasDecryptedAnyHTTPS = true
                }
            }
            retainedBytes += item.requestBodyData.count + item.responseBodyData.count
            if !retainedIDs.insert(item.id).inserted, let existingIdx = entries.firstIndex(where: { $0.id == item.id }) {
                retainedBytes -= entries[existingIdx].requestBodyData.count + entries[existingIdx].responseBodyData.count
                entries[existingIdx] = item
            } else {
                entries.append(item)
            }
        }

        if entries.count > Self.maxEntries {
            let overflow = entries.count - Self.maxEntries
            var removedStarred = false
            for removed in entries.prefix(overflow) {
                retainedIDs.remove(removed.id)
                retainedBytes -= removed.requestBodyData.count + removed.responseBodyData.count
                if starredIDs.remove(removed.id) != nil { removedStarred = true }
                if diffBaselineEntryID == removed.id { diffBaselineEntryID = nil }
            }
            if removedStarred { starredRevision &+= 1 }
            entries.removeFirst(overflow)
            if let sel = selectedEntryID, !entries.contains(where: { $0.id == sel }) {
                selectedEntryID = nil
            }
        }
        enforcePayloadMemoryBudget()
        entriesRevision &+= 1
        invalidateDerivedCaches()
    }

    /// 当捕获了大量图片/大 JSON 响应时，按时间从旧到新释放超出 64 MB 预算的原始正文，保留列表元数据与当前选中项，防止长时间抓包内存膨胀
    private func enforcePayloadMemoryBudget() {
        guard retainedBytes > Self.maxTotalPayloadBytes else { return }
        var trimmedAny = false
        for idx in entries.indices where retainedBytes > Self.maxTotalPayloadBytes {
            if entries[idx].id == selectedEntryID { continue }
            let freed = entries[idx].requestBodyData.count + entries[idx].responseBodyData.count
            guard freed > 0 else { continue }
            if !entries[idx].requestBodyData.isEmpty { entries[idx].requestBodyTruncated = true }
            if !entries[idx].responseBodyData.isEmpty { entries[idx].responseBodyTruncated = true }
            entries[idx].requestBodyData = Data()
            entries[idx].responseBodyData = Data()
            retainedBytes -= freed
            trimmedAny = true
        }
        if trimmedAny {
            // 释放过滤缓存，绝不让缓存额外持有已被裁剪释放的旧 `Data`
            cachedFilterKey = nil
            cachedFilteredEntries.removeAll(keepingCapacity: false)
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
        harImportTask?.cancel()
        harImportTask = nil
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
            entriesRevision &+= 1
            starredRevision &+= 1
            invalidateDerivedCaches()
            return
        }
        entries.removeAll()
        retainedBytes = 0
        retainedIDs.removeAll()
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
        entriesRevision &+= 1
        starredRevision &+= 1
        invalidateDerivedCaches()
    }

    func clearEntries(forHost host: String) {
        harImportTask?.cancel()
        harImportTask = nil
        flushPendingBatch()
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
        entriesRevision &+= 1
        starredRevision &+= 1
        invalidateDerivedCaches()
    }

    private func recomputeCounters() {
        retainedBytes = entries.reduce(0) { $0 + $1.requestBodyData.count + $1.responseBodyData.count }
        retainedIDs = Set(entries.map(\.id))
        starredIDs.formIntersection(retainedIDs)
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
            if item.kind.isTLSFailure { tlsErr += 1 }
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
        guard let entry = selectedEntry, entry.canReplay, !isReplaying else { return }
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

    private func ensureDomainSummaryCache() {
        guard cachedDomainSummariesRevision != entriesRevision else { return }
        var counts: [String: (displayHost: String, count: Int, err: Int)] = [:]
        counts.reserveCapacity(64)
        for entry in entries where !entry.isMarker && !entry.host.isEmpty {
            let lower = entry.host.lowercased()
            var cur = counts[lower] ?? (entry.host, 0, 0)
            cur.count += 1
            if entry.isError { cur.err += 1 }
            counts[lower] = cur
        }
        var map: [String: (host: String, count: Int, errorCount: Int)] = [:]
        map.reserveCapacity(counts.count)
        var list: [(host: String, count: Int, errorCount: Int)] = []
        list.reserveCapacity(counts.count)
        for (lower, val) in counts {
            let item = (host: val.displayHost, count: val.count, errorCount: val.err)
            map[lower] = item
            list.append(item)
        }
        list.sort { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.host < rhs.host
        }
        cachedDomainSummaries = list
        cachedDomainSummaryMap = map
        cachedDomainSummariesRevision = entriesRevision
    }

    /// 按主机域名汇总统计（每批 `entriesRevision` 仅聚合一次，供 Charles / Proxyman 风格「按域名分组」视图使用）
    func domainSummaries() -> [(host: String, count: Int, errorCount: Int)] {
        ensureDomainSummaryCache()
        return cachedDomainSummaries
    }

    /// 按小写域名 O(1) 查表字典（供侧边栏置顶与静音域名列表零重复聚合读取）
    func domainSummaryMap() -> [String: (host: String, count: Int, errorCount: Int)] {
        ensureDomainSummaryCache()
        return cachedDomainSummaryMap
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
        let key = FocusCountsCacheKey(
            entriesRevision: entriesRevision,
            starredRevision: starredRevision,
            projectDomains: projectDomains
        )
        if cachedFocusCountsKey == key, let hit = cachedFocusCounts[filter] {
            return hit
        }
        let lowerProjectDomains = projectDomains.map { $0.lowercased() }
        var allCount = 0
        var projectCount = 0
        var errorCount = 0
        var mockedCount = 0
        var starredCount = 0
        for entry in entries where !entry.isMarker {
            allCount += 1
            if lowerProjectDomains.isEmpty {
                projectCount += 1
            } else {
                let h = entry.host.lowercased()
                if lowerProjectDomains.contains(where: { h == $0 || h.hasSuffix(".\($0)") }) {
                    projectCount += 1
                }
            }
            if entry.isError { errorCount += 1 }
            if entry.kind == .mocked || entry.kind == .mappedRemote { mockedCount += 1 }
            if starredIDs.contains(entry.id) { starredCount += 1 }
        }
        let result: [NetworkFocusFilter: Int] = [
            .all: allCount,
            .projectOnly: projectCount,
            .errorsOnly: errorCount,
            .mockedOnly: mockedCount,
            .starredOnly: starredCount
        ]
        cachedFocusCountsKey = key
        cachedFocusCounts = result
        return result[filter] ?? 0
    }

    // MARK: - 过滤、高级查询语法与列排序

    var hasActiveFilters: Bool {
        focusFilter != .all || contentTypeFilter != .all || statusFilter != .all ||
        selectedHostFilter != nil || selectedPathPrefixFilter != nil || methodFilter != "ALL" || !searchQuery.isEmpty
    }

    /// 清除当前查询条件，保留长期静音规则、排序和抓包状态。
    func resetFilters() {
        focusFilter = .all
        contentTypeFilter = .all
        statusFilter = .all
        selectedHostFilter = nil
        selectedPathPrefixFilter = nil
        methodFilter = "ALL"
        searchQuery = ""
    }

    func filteredEntries(projectDomains: [String], mutedDomains: [String] = []) -> [NetworkCaptureEntry] {
        let cacheKey = FilterCacheKey(
            entriesRevision: entriesRevision,
            starredRevision: starredRevision,
            focusFilter: focusFilter,
            contentTypeFilter: contentTypeFilter,
            statusFilter: statusFilter,
            selectedHostFilter: selectedHostFilter,
            selectedPathPrefixFilter: selectedPathPrefixFilter,
            methodFilter: methodFilter,
            searchQuery: searchQuery,
            sortColumn: sortColumn,
            sortDirection: sortDirection,
            projectDomains: projectDomains,
            mutedDomains: mutedDomains
        )
        if cachedFilterKey == cacheKey {
            return cachedFilteredEntries
        }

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
                guard (entry.statusCode ?? 0) >= 500 || entry.kind.isTLSFailure || entry.errorMessage != nil else { return false }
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
        cachedFilterKey = cacheKey
        cachedFilteredEntries = filtered
        return filtered
    }

    @ObservationIgnored private var harImportTask: Task<[NetworkCaptureEntry], Error>?

    /// 文件读取和解析在后台完成，清空列表或重新导入后丢弃过期结果。
    /// - Parameter url: 用户选择的本地 HAR 文件。
    /// - Returns: 本次加入会话的记录数。
    /// - Throws: 文件不可读、超出预算或导入已取消。
    func importHARFile(_ url: URL) async throws -> Int {
        harImportTask?.cancel()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard (info.fileSize ?? 0) <= Self.maxTotalPayloadBytes else { throw CocoaError(.fileReadTooLarge) }
            guard info.isRegularFile == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: Self.maxTotalPayloadBytes + 1) ?? Data()
            guard data.count <= Self.maxTotalPayloadBytes else { throw CocoaError(.fileReadTooLarge) }
            try Task.checkCancellation()
            return Self.decodeHAR(data)
        }
        harImportTask = task
        defer { if harImportTask == task { harImportTask = nil } }
        let batch = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard harImportTask == task, !Task.isCancelled else { throw CancellationError() }
        return appendHAR(batch)
    }

    /// - Parameter data: HAR 1.2 文件内容。
    /// - Returns: 按原顺序保留最近一个会话容量的记录。
    nonisolated static func decodeHAR(_ data: Data) -> [NetworkCaptureEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let log = root["log"] as? [String: Any],
              let rawEntries = log["entries"] as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFallback = ISO8601DateFormatter()

        var batch: [NetworkCaptureEntry] = []
        for item in rawEntries.reversed() {
            if Task.isCancelled { return [] }
            if batch.count == maxEntries { break }
            guard let req = item["request"] as? [String: Any],
                  let urlStr = req["url"] as? String,
                  let comps = URLComponents(string: urlStr),
                  let host = comps.host, !host.isEmpty else { continue }

            let method = (req["method"] as? String ?? "GET").uppercased()
            let scheme = (comps.scheme ?? "https").lowercased()
            let port = comps.port ?? (scheme == "https" ? 443 : 80)
            guard ["http", "https", "ws", "wss"].contains(scheme), (1...65535).contains(port) else { continue }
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
                guard let value = item["time"] as? Double, value > 0 else { return 0 }
                return Int(exactly: value.rounded()) ?? 0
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
                requestBodyTruncated: reqBodyData.count > NetworkProxyServer.maxCaptureBodyBytes || (req["bodySize"] as? Int ?? 0) > reqBodyData.count,
                responseHeaders: respHeaders,
                responseBodyData: Data(respBodyData.prefix(NetworkProxyServer.maxCaptureBodyBytes)),
                responseBodyTruncated: respBodyData.count > NetworkProxyServer.maxCaptureBodyBytes || totalBytes > Int64(respBodyData.count),
                totalResponseBytes: totalBytes,
                kind: scheme == "https" ? .httpsDecrypted : .http,
                clientIP: "HAR 导入"
            )
            batch.append(entry)
        }
        return batch.reversed()
    }

    @discardableResult
    func appendHAR(_ batch: [NetworkCaptureEntry]) -> Int {
        if !batch.isEmpty {
            pendingBatch.append(contentsOf: batch)
            flushPendingBatch()
            if selectedEntryID == nil {
                selectedEntryID = entries.first(where: { !$0.isMarker })?.id
            }
        }
        return batch.count
    }

    // MARK: - 纯函数工具：脱敏 / cURL / QA 缺陷单 / HAR / Pretty JSON

    nonisolated static let sensitiveHeaderKeys: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie",
        "x-token", "token", "x-auth-token", "x-api-key", "api-key", "apikey"
    ]

    nonisolated static func isSensitiveHeader(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitiveHeaderKeys.contains(lower) { return true }
        return lower.contains("token") || lower.contains("secret") || lower.contains("password") || lower.contains("cookie")
    }

    static func displayHeaderValue(name: String, value: String, maskSensitive: Bool) -> String {
        guard maskSensitive && isSensitiveHeader(name) else { return value }
        return "••••••••"
    }

    /// - Parameter entry: 内存中的原始请求。
    /// - Returns: 分享时仅保留常见的非敏感环境值。
    nonisolated static func shareURL(_ entry: NetworkCaptureEntry) -> String {
        guard var url = URLComponents(string: entry.fullURL) else { return "https://invalid.invalid/" }
        url.user = nil
        url.password = nil
        url.fragment = nil
        url.queryItems = url.queryItems?.map { item in
            if item.name == "env", ["qa", "prod", "dev", "test", "staging"].contains(item.value ?? "") { return item }
            return URLQueryItem(name: item.name, value: "REDACTED")
        }
        var maskNext = false
        url.path = url.path.components(separatedBy: "/").map { part in
            defer { maskNext = isSensitiveHeader(part) || ["users", "user", "email", "phone", "session"].contains(part.lowercased()) }
            return maskNext || part.contains("@") || part.count > 24 || Int64(part) != nil ? "REDACTED" : part
        }.joined(separator: "/")
        return url.string ?? "https://invalid.invalid/"
    }

    private nonisolated static func shareHeader(_ name: String, _ value: String) -> String {
        guard ["content-type", "accept", "content-length", "content-encoding"].contains(name.lowercased()) else { return "REDACTED" }
        return String(value.prefix(while: { $0 != ";" }))
    }

    static func generateCurl(for entry: NetworkCaptureEntry, maskSensitive: Bool) -> String {
        guard entry.method.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { return "" }
        var parts: [String] = ["curl -X \(entry.method)"]
        let escapedURL = (maskSensitive ? shareURL(entry) : entry.fullURL).replacingOccurrences(of: "'", with: "'\\''")
        parts.append("'\(escapedURL)'")
        for header in entry.requestHeaders {
            let lower = header.key.lowercased()
            if lower == "host" || lower == "content-length" || lower == "accept-encoding" { continue }
            let val = (maskSensitive ? shareHeader(header.key, header.value) : header.value)
                .replacingOccurrences(of: "'", with: "'\\''")
            guard !header.key.contains("'"), !header.key.contains("\n"), !header.key.contains("\r") else { continue }
            parts.append("-H '\(header.key): \(val)'")
        }
        if !maskSensitive, !entry.requestBodyData.isEmpty,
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
        let statusLine = entry.statusCode.map { "HTTP \($0)" } ?? entry.kind.badgeText
        var lines: [String] = [
            "### 接口异常缺陷记录（自动脱敏）",
            "",
            "- **应用**：\(appName.isEmpty ? "iOS App" : appName)",
            "- **设备**：\(deviceName.isEmpty ? "真机" : deviceName)",
            "- **时间**：\(df.string(from: entry.timestamp))",
            "- **接口**：`\(entry.method) \(shareURL(entry))`",
            "- **结果**：`\(statusLine)` · 耗时 `\(entry.durationMs) ms` · 响应 `\(entry.formattedSize)`"
        ]
        lines.append("#### 脱敏请求模板（已省略正文与错误原文）")
        lines.append("```bash")
        lines.append(generateCurl(for: entry, maskSensitive: true))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    nonisolated static func exportRedactedHAR(entries: [NetworkCaptureEntry]) -> Data? {
        let iso = ISO8601DateFormatter()
        let harEntries: [[String: Any]] = entries.filter { !$0.isMarker }.map { entry in
            let reqHeaders: [[String: String]] = entry.requestHeaders.map { h in
                [
                    "name": h.key,
                    "value": shareHeader(h.key, h.value)
                ]
            }
            let respHeaders: [[String: String]] = entry.responseHeaders.map { h in
                [
                    "name": h.key,
                    "value": shareHeader(h.key, h.value)
                ]
            }

            return [
                "startedDateTime": iso.string(from: entry.timestamp),
                "time": entry.durationMs,
                "request": [
                    "method": entry.method,
                    "url": shareURL(entry),
                    "httpVersion": "HTTP/1.1",
                    "headers": reqHeaders,
                    "bodySize": entry.requestBodyData.count
                ],
                "response": [
                    "status": entry.statusCode ?? 0,
                    "statusText": HTTPURLResponse.localizedString(forStatusCode: entry.statusCode ?? 0),
                    "httpVersion": "HTTP/1.1",
                    "headers": respHeaders,
                    "content": [
                        "size": entry.totalResponseBytes,
                        "mimeType": shareHeader("Content-Type", entry.responseContentType),
                        "comment": "脱敏导出已省略正文"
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
                    "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
                ],
                "entries": harEntries
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    nonisolated static func prettyPrintedJSON(from data: Data) -> String? {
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

    nonisolated enum DecodedBodyKind: String, Sendable, Equatable {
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

    nonisolated struct DecodedBodyPayload: Sendable {
        let kind: DecodedBodyKind
        let encodingLabel: String
        let autoDecompressedGzip: Bool
        let effectiveData: Data
        let rawText: String
        let prettyText: String
        let isSyntaxJSON: Bool

        var canGenerateModel: Bool {
            guard !effectiveData.isEmpty, effectiveData.count <= ModelSample.limit else { return false }
            return isSyntaxJSON || kind == .xml || effectiveData.starts(with: "bplist00".utf8) ||
                (kind == .text && rawText.prefix(256).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<"))
        }

        /// - Returns: 只复制结构化正文，避免导入认证头和查询串。
        /// - Throws: 无法识别、正文已释放或二进制属性列表无效。
        func modelText() throws -> String {
            guard canGenerateModel else { throw ModelSample.Failure("此正文无法识别为 JSON、XML 或 Plist") }
            if effectiveData.starts(with: "bplist00".utf8) { return try ModelSample.text(effectiveData) }
            let source = isSyntaxJSON && prettyText.utf8.count <= ModelSample.limit ? prettyText : rawText
            guard source.utf8.count <= ModelSample.limit else { throw ModelSample.Failure("转换后超过 8 MiB") }
            return source
        }
    }

    nonisolated static func decodeBodyPayload(data rawData: Data, contentType: String) -> DecodedBodyPayload {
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

    nonisolated static let hexPreviewLimit = 64 * 1024

    /// 限制转换规模，避免大正文展开为数百万个字符。
    static func formatHexDump(_ data: Data, maxBytes: Int = hexPreviewLimit) -> String {
        guard !data.isEmpty else { return "" }
        let maxBytes = max(0, maxBytes)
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
            lines.append("… 其余 \(ByteCountFormatter.string(fromByteCount: Int64(data.count - maxBytes), countStyle: .file)) 未展开，可导出已捕获的数据。")
        }
        return lines.joined(separator: "\n")
    }

    private nonisolated static func stripUTF8BOM(_ data: Data) -> Data {
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            return Data(data.dropFirst(3))
        }
        return data
    }

    private nonisolated static func decodeTextWithCharset(_ data: Data, contentType: String) -> (String?, String) {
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

    private nonisolated static func isLikelyBinary(data: Data, decodedSample: String) -> Bool {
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

    private nonisolated static func extractPrettyJSONP(from text: String) -> String? {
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

    private nonisolated static func formatFormURLEncoded(_ text: String) -> String {
        let pairs = text.split(separator: "&")
        guard !pairs.isEmpty else { return text }
        return pairs.map { pair -> String in
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
            let v = kv.count > 1
                ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1]))
                : ""
            return "\(k) = \(v)"
        }.joined(separator: "\n")
    }

    /// 零外部依赖 Gzip 解压（zlib `inflateInit2_` with `16 + MAX_WBITS`，带 8 MB 解压炸弹防护上限）
    nonisolated static func gunzip(_ data: Data, maxOutputBytes: Int = 8 * 1024 * 1024) -> Data? {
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

extension AppStore {
    /// 仅在原子写入成功后提示完成，避免磁盘错误被误报为导出成功。
    /// - Parameters:
    ///   - url: 保存面板确认的目标。
    ///   - makeData: 在后台生成的文件内容。
    func saveNetworkFile(to url: URL, makeData: @escaping @Sendable () -> Data?) {
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    guard let data = makeData() else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: url, options: .atomic)
                }.value
                self?.showToast("已导出「\(url.lastPathComponent)」")
            } catch {
                self?.showToast("导出失败，\(error.localizedDescription)", isError: true)
            }
        }
    }
}
