import Foundation
import AppKit

/// 构建自动化、发版日志与抓包配置领域扩展：将新功能解耦于独立文件，避免主 AppStore.swift 继续膨胀。
extension AppStore {
    // MARK: - 自愈式构建一键修复

    func retryWithDisabledScriptSandboxing(for projectID: UUID) {
        guard !isBuildLaunchBusy else { return }
        updateProject(projectID) { $0.injectDisableUserScriptSandboxing = true }
        activityCenter.record(
            category: .build,
            status: .info,
            title: "已启用无损脚本沙盒绕过并重新打包",
            detail: "仅命令行注入 ENABLE_USER_SCRIPT_SANDBOXING=NO，不修改工程源码",
            projectID: projectID
        )
        startBuild(for: projectID)
    }

    func retryWithIsolatedSPMCache(for projectID: UUID) {
        guard !isBuildLaunchBusy else { return }
        updateProject(projectID) { $0.useIsolatedSPMCache = true }
        activityCenter.record(
            category: .build,
            status: .info,
            title: "已启用隔离 SwiftPM 缓存并重新打包",
            detail: "规避与 Xcode IDE 的依赖缓存锁冲突",
            projectID: projectID
        )
        startBuild(for: projectID)
    }

    func openKeychainAccessApp() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Keychain Access.app")
        NSWorkspace.shared.open(url)
        showToast("已打开「钥匙串访问」，请解锁登录钥匙串后重试打包")
    }

    /// R3.3 就地自愈：清理本工程专属受管隔离编译缓存（保留 SourcePackages、绝不触碰 Xcode 共享 DerivedData）后立即重试打包。
    func retryAfterCleaningProjectIsolatedCache(for projectID: UUID) {
        guard !isBuildLaunchBusy else { return }
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                BuildCacheManager.cleanProjectCache(projectID: projectID, includeSourcePackages: false)
            }.value
            if res.skippedInUseCount > 0 && res.removedCount == 0 {
                showToast("该工程隔离缓存正被其他编译任务占用，已保护跳过", isError: true)
                return
            }
            updateProject(projectID) { proj in
                if proj.derivedDataPolicy == .legacyUnset {
                    proj.derivedDataPolicy = .persistentIsolated
                }
            }
            activityCenter.record(
                category: .build,
                status: .info,
                title: "已清理专属隔离缓存并重新打包",
                detail: "释放 \(ByteCountFormatter.string(fromByteCount: res.reclaimedBytes, countStyle: .file))，保留 SwiftPM 依赖",
                projectID: projectID
            )
            startBuild(for: projectID)
        }
    }

    /// R3.3 就地自愈：一键复制 `xcode-select` 切换命令。
    func copyXcodeSelectFixCommand() {
        let cmd = "sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
        ClipboardHelper.copy(cmd)
        showToast("已复制修复命令：\(cmd)")
    }

    /// R3.1 编完即装 + 聚焦抓包执行器：
    /// - 精确绑定本次 `ipaPath`、`projectID` 与目标 `deviceID`；
    /// - 中途拔线绝不自动改投其他真机；
    /// - 安装前由 `DeviceInstallService.installIPA` 复跑完整 6 维准入；
    /// - 聚焦抓包按本次构建工程域名过滤，若未配置域名或代理未运行给出清晰引导。
    func executePostBuildWorkflow(binding: PostBuildWorkflowBinding, record: BuildRecord) async {
        guard record.status == .succeeded, record.packagingType != .testFlight else { return }

        if let targetDeviceID = binding.autoInstallDeviceID {
            guard let ipaPath = record.ipaPath, !ipaPath.isEmpty else {
                showToast("编完即装已跳过：本次构建未产出可安装的 IPA 文件", isError: true)
                return
            }
            if !inMemoryOnly && postBuildInstallerOverride == nil {
                await refreshConnectedDevices()
            }
            guard let exactDevice = deviceHub.devices.first(where: { $0.identifier == targetDeviceID && $0.isAvailableNow }) else {
                showToast("编完即装已中止：原绑定设备已离线或拔线（绝不自动改投其他真机）", isError: true)
                activityCenter.record(
                    category: .device,
                    status: .warning,
                    title: "编完即装中止：绑定设备已离线",
                    detail: "设备 ID：\(targetDeviceID)，已按安全原则停止安装",
                    projectID: binding.projectID
                )
                return
            }
            guard !isInstallingToDevice && !deviceHub.isBatchInstalling else {
                showToast("编完即装已跳过：当前已有真机安装任务正在执行", isError: true)
                return
            }

            isInstallingToDevice = true
            defer { isInstallingToDevice = false }
            let result: (succeeded: Bool, message: String)
            if let override = postBuildInstallerOverride {
                result = await override(ipaPath, exactDevice)
            } else {
                result = await DeviceInstallService.installIPA(ipaPath: ipaPath, to: exactDevice)
            }

            showToast(result.message, isError: !result.succeeded)
            activityCenter.record(
                category: .device,
                status: result.succeeded ? .succeeded : .failed,
                title: result.succeeded ? "编完即装成功 · \(exactDevice.name)" : "编完即装失败 · \(exactDevice.name)",
                detail: result.message,
                projectID: binding.projectID
            )
            guard result.succeeded else { return }
        }

        if binding.focusNetworkCapture {
            let domains = projectFocusDomains(for: binding.projectID)
            networkCapture.focusFilter = domains.isEmpty ? .all : .projectOnly
            networkCapture.selectedHostFilter = nil
            networkCapture.selectedPathPrefixFilter = nil
            navigate(to: .networkDebugger, projectID: binding.projectID)

            if domains.isEmpty {
                showToast("已切换至网络抓包；当前工程尚未配置关注域名，可在工程设置中一键添加抓包关注域名")
            } else if !networkCapture.isRunning {
                showToast("已切换并聚焦「\(record.projectName)」工程域名，点击左上角「开启抓包」即可开始联调")
            } else {
                showToast("已聚焦「\(record.projectName)」工程域名（\(domains.count) 个）进入实时抓包")
            }
        }
    }

    // MARK: - .xcarchive 15 秒免编译换渠道极速再导出

    func reexportFromArchive(archivePath: String, for projectID: UUID, targetPackagingType: PackagingType) {
        guard !isBuildLaunchBusy else {
            showToast("当前已有构建任务正在准备或运行", isError: true)
            return
        }
        guard let scan = projects.first(where: { $0.id == projectID })?.lastScan else {
            showToast("请先扫描工程，确认 Bundle ID", isError: true)
            return
        }
        if let issue = BuildEngine.archiveIssue(at: archivePath, expected: scan.bundleIdentifier) {
            showToast(issue, isError: true)
            return
        }
        let appsDir = URL(fileURLWithPath: archivePath).appendingPathComponent("Products/Applications").path
        guard FileManager.default.fileExists(atPath: archivePath),
              FileManager.default.fileExists(atPath: appsDir) else {
            showToast("归档文件不存在或缺少 Products/Applications 目录：\(URL(fileURLWithPath: archivePath).lastPathComponent)", isError: true)
            return
        }
        // 在改动任何工程配置前先原子预占重导请求，绑定工程、归档路径与目标打包类型，防止等待期并发请求串用或覆盖
        pendingReexportRequest = PendingReexportRequest(
            projectID: projectID,
            archivePath: archivePath,
            targetPackagingType: targetPackagingType
        )
        navigate(to: .build, projectID: projectID)
        activityCenter.record(
            category: .build,
            status: .running,
            title: "开始免编译极速再导出（\(targetPackagingType.title)）",
            detail: URL(fileURLWithPath: archivePath).lastPathComponent,
            projectID: projectID
        )
        startBuild(for: projectID)
    }

    // MARK: - Git 智能三版发版日志

    func generateSmartReleaseNotesBundle(for projectID: UUID) async -> GeneratedReleaseNotesBundle {
        guard let proj = projects.first(where: { $0.id == projectID }) else {
            return GeneratedReleaseNotesBundle(
                commitCount: 0,
                filteredNoiseCount: 0,
                rangeLabel: "本次迭代",
                engineeringText: "",
                teamQAText: "",
                appStoreReviewText: ""
            )
        }
        let version = proj.lastScan?.marketingVersion ?? "1.0.0"
        let build = proj.lastScan?.buildNumber ?? "1"
        return await ReleaseNotesGeneratorService.generateFromGit(
            repoPath: proj.rootPath,
            sinceCommit: proj.lastBuiltCommitHash,
            appName: proj.displayTitle,
            version: version,
            buildNumber: build
        )
    }

    // MARK: - 网络抓包规则与绕过域名持久化管理

    func saveNetworkMockRule(_ rule: NetworkMockRule) {
        if let idx = networkMockRules.firstIndex(where: { $0.id == rule.id }) {
            networkMockRules[idx] = rule
        } else {
            networkMockRules.insert(rule, at: 0)
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func toggleNetworkMockRule(id: UUID) {
        guard let idx = networkMockRules.firstIndex(where: { $0.id == id }) else { return }
        networkMockRules[idx].isEnabled.toggle()
        persist()
        syncAllNetworkProxyRules()
    }

    func disableAllNetworkMockRules() {
        for idx in networkMockRules.indices {
            networkMockRules[idx].isEnabled = false
        }
        persist()
        syncAllNetworkProxyRules()
        showToast("已暂停全部本地 Mock 规则")
    }

    func deleteNetworkMockRule(id: UUID) {
        networkMockRules.removeAll { $0.id == id }
        persist()
        syncAllNetworkProxyRules()
    }

    func syncAllNetworkProxyRules() {
        networkCapture.syncProxyRules(
            mockRules: networkMockRules,
            mapRemoteRules: networkMapRemoteRules,
            breakpointRules: networkBreakpointRules,
            bypassDomains: networkBypassDomains,
            pinnedDomains: networkPinnedDomains
        )
    }

    func saveNetworkBreakpointRule(_ rule: NetworkBreakpointRule) {
        if let idx = networkBreakpointRules.firstIndex(where: { $0.id == rule.id }) {
            let wasEnabled = networkBreakpointRules[idx].isEnabled
            networkBreakpointRules[idx] = rule
            if wasEnabled && !rule.isEnabled {
                networkCapture.breakpointQueue.passThroughAll(forRuleID: rule.id)
            }
        } else {
            networkBreakpointRules.insert(rule, at: 0)
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func toggleNetworkBreakpointRule(id: UUID) {
        guard let idx = networkBreakpointRules.firstIndex(where: { $0.id == id }) else { return }
        networkBreakpointRules[idx].isEnabled.toggle()
        if !networkBreakpointRules[idx].isEnabled {
            networkCapture.breakpointQueue.passThroughAll(forRuleID: id)
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func deleteNetworkBreakpointRule(id: UUID) {
        networkCapture.breakpointQueue.passThroughAll(forRuleID: id)
        networkBreakpointRules.removeAll { $0.id == id }
        persist()
        syncAllNetworkProxyRules()
    }

    func createQuickBreakpointRule(
        from entry: NetworkCaptureEntry,
        interceptRequest: Bool,
        interceptResponse: Bool
    ) {
        let dirLabel = (interceptRequest && interceptResponse) ? "双向" : (interceptRequest ? "请求" : "响应")
        let rule = NetworkBreakpointRule(
            name: "断点(\(dirLabel)) · \(entry.path)",
            isEnabled: true,
            method: entry.method,
            hostPattern: entry.host,
            pathPattern: entry.path,
            interceptRequest: interceptRequest,
            interceptResponse: interceptResponse
        )
        saveNetworkBreakpointRule(rule)
        if !networkCapture.breakpointQueue.isEnabled {
            networkCapture.breakpointQueue.isEnabled = true
        }
        showToast("已创建并启用断点规则「\(rule.name)」")
    }

    func saveNetworkMapRemoteRule(_ rule: NetworkMapRemoteRule) {
        if let idx = networkMapRemoteRules.firstIndex(where: { $0.id == rule.id }) {
            networkMapRemoteRules[idx] = rule
        } else {
            networkMapRemoteRules.insert(rule, at: 0)
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func toggleNetworkMapRemoteRule(id: UUID) {
        guard let idx = networkMapRemoteRules.firstIndex(where: { $0.id == id }) else { return }
        networkMapRemoteRules[idx].isEnabled.toggle()
        persist()
        syncAllNetworkProxyRules()
    }

    func disableAllNetworkMapRemoteRules() {
        for idx in networkMapRemoteRules.indices {
            networkMapRemoteRules[idx].isEnabled = false
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func disableAllNetworkBreakpointRules() {
        networkCapture.breakpointQueue.isEnabled = false
        networkCapture.breakpointQueue.passThroughAllPending()
        for idx in networkBreakpointRules.indices {
            networkBreakpointRules[idx].isEnabled = false
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func deleteNetworkMapRemoteRule(id: UUID) {
        networkMapRemoteRules.removeAll { $0.id == id }
        persist()
        syncAllNetworkProxyRules()
    }

    func exportNetworkRuleBundleData() -> Data? {
        let bundle = NetworkRuleBundle(
            mockRules: networkMockRules,
            mapRemoteRules: networkMapRemoteRules,
            breakpointRules: networkBreakpointRules
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(bundle)
    }

    @discardableResult
    func importNetworkRuleBundleData(_ data: Data) -> (mocks: Int, maps: Int, breakpoints: Int)? {
        guard let bundle = try? JSONDecoder().decode(NetworkRuleBundle.self, from: data) else {
            return nil
        }
        var addedMocks = 0
        for rule in bundle.mockRules {
            if let idx = networkMockRules.firstIndex(where: { $0.id == rule.id }) {
                networkMockRules[idx] = rule
            } else {
                networkMockRules.append(rule)
                addedMocks += 1
            }
        }
        var addedMaps = 0
        for rule in bundle.mapRemoteRules {
            if let idx = networkMapRemoteRules.firstIndex(where: { $0.id == rule.id }) {
                networkMapRemoteRules[idx] = rule
            } else {
                networkMapRemoteRules.append(rule)
                addedMaps += 1
            }
        }
        var addedBreakpoints = 0
        for rule in bundle.breakpointRules {
            if let idx = networkBreakpointRules.firstIndex(where: { $0.id == rule.id }) {
                networkBreakpointRules[idx] = rule
            } else {
                networkBreakpointRules.append(rule)
                addedBreakpoints += 1
            }
        }
        persist()
        syncAllNetworkProxyRules()
        return (addedMocks, addedMaps, addedBreakpoints)
    }

    func addNetworkBypassDomain(_ host: String) {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, !networkBypassDomains.contains(clean) else { return }
        networkBypassDomains.append(clean)
        persist()
        syncAllNetworkProxyRules()
        showToast("已将「\(clean)」加入直连放行列表")
    }

    func removeNetworkBypassDomain(_ host: String) {
        networkBypassDomains.removeAll { $0.caseInsensitiveCompare(host) == .orderedSame }
        persist()
        syncAllNetworkProxyRules()
    }

    func toggleMutedCaptureDomain(_ host: String) {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        if let idx = networkMutedDomains.firstIndex(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            networkMutedDomains.remove(at: idx)
            showToast("已恢复显示域名「\(clean)」")
        } else {
            networkMutedDomains.append(clean)
            if networkCapture.selectedHostFilter?.caseInsensitiveCompare(clean) == .orderedSame {
                networkCapture.selectedHostFilter = nil
                networkCapture.selectedPathPrefixFilter = nil
            }
            showToast("已静音隐藏域名「\(clean)」（不影响手机正常联网）")
        }
        persist()
    }

    func clearAllMutedCaptureDomains() {
        networkMutedDomains.removeAll()
        persist()
        showToast("已恢复显示全部已静音域名")
    }

    func addProjectCaptureDomain(_ host: String, for projectID: UUID) {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        updateProject(projectID) { proj in
            if !proj.customCaptureDomains.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                proj.customCaptureDomains.append(clean)
            }
        }
        showToast("已将「\(clean)」关联为当前工程接口域名")
    }

    /// 汇总当前工程自动识别 + 用户手动添加的接口关注域名
    func projectFocusDomains(for projectID: UUID?) -> [String] {
        guard let pid = projectID, let proj = projects.first(where: { $0.id == pid }) else { return [] }
        var domains = Set(proj.customCaptureDomains.map { $0.lowercased() })
        if let scan = proj.lastScan {
            for raw in scan.entitlements.associatedDomains {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let domain: String
                if let colon = trimmed.firstIndex(of: ":") {
                    domain = String(trimmed[trimmed.index(after: colon)...])
                        .components(separatedBy: "?").first ?? ""
                } else {
                    domain = trimmed.components(separatedBy: "?").first ?? ""
                }
                let clean = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !clean.isEmpty { domains.insert(clean) }
            }
        }
        return domains.sorted()
    }

    func togglePinnedCaptureDomain(_ host: String) {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        if let idx = networkPinnedDomains.firstIndex(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            networkPinnedDomains.remove(at: idx)
            showToast("已取消置顶域名「\(clean)」")
        } else {
            networkPinnedDomains.insert(clean, at: 0)
            showToast("已置顶关注域名「\(clean)」")
        }
        persist()
        syncAllNetworkProxyRules()
    }

    func openNetworkDebugger() {
        navigate(to: .networkDebugger)
    }
}
