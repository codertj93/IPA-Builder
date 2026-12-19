import Foundation
import AppKit

/// 构建自动化、发版日志与抓包配置领域扩展：将新功能解耦于独立文件，避免主 AppStore.swift 继续膨胀。
extension AppStore {
    // MARK: - 自愈式构建一键修复

    func retryWithDisabledScriptSandboxing(for projectID: UUID) {
        guard !isBuilding else { return }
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
        guard !isBuilding else { return }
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

    // MARK: - .xcarchive 15 秒免编译换渠道极速再导出

    func reexportFromArchive(archivePath: String, for projectID: UUID, targetPackagingType: PackagingType) {
        guard !isBuilding else {
            showToast("当前已有构建任务正在运行", isError: true)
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
        updateProject(projectID) { proj in
            proj.selectedPackagingType = targetPackagingType
            if let currentDistID = proj.selectedDistributionID,
               let dist = distributionProfiles.first(where: { $0.id == currentDistID }) {
                let compatible = (dist.platform == .testFlight)
                    ? (targetPackagingType == .testFlight)
                    : (targetPackagingType != .testFlight)
                if !compatible {
                    proj.selectedDistributionID = nil
                }
            }
        }
        pendingArchiveReexportPath = archivePath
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
            bypassDomains: networkBypassDomains,
            pinnedDomains: networkPinnedDomains
        )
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

    func deleteNetworkMapRemoteRule(id: UUID) {
        networkMapRemoteRules.removeAll { $0.id == id }
        persist()
        syncAllNetworkProxyRules()
    }

    func exportNetworkRuleBundleData() -> Data? {
        let bundle = NetworkRuleBundle(
            mockRules: networkMockRules,
            mapRemoteRules: networkMapRemoteRules
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(bundle)
    }

    @discardableResult
    func importNetworkRuleBundleData(_ data: Data) -> (mocks: Int, maps: Int)? {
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
        persist()
        syncAllNetworkProxyRules()
        return (addedMocks, addedMaps)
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
